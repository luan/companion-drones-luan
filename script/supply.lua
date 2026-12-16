local supply = {}

-- Chests refreshed per tick. A factory of N supply chests settles within N / 256 refreshing ticks;
-- chests the crew takes from are refreshed at once. Raise only if stale counts become noticeable.
local refresh_budget = 256

local function network_id(pole)
    local id
    for _, network in pairs(pole.electric_network.parent_network.sub_networks) do
        if not id or network.id < id then id = network.id end
    end
    return id
end

local function key_of(item)
    return item.name .. ":" .. (item.quality or "normal")
end

-- A logistics network counts and serves its storage, provider and buffer chests natively, so those are
-- bucketed by network; requesters and plain chests are only reachable through the index.
local function bucket_of(chest)
    if chest.type ~= "logistic-container" or chest.prototype.logistic_mode == "requester" then return 0 end
    local network = chest.logistic_network
    return network and network.network_id or 0
end

local function forget(index, unit)
    local entry = index.contents[unit]
    if not entry then return end
    local totals, holders = index.totals[entry.bucket], index.holders[entry.bucket]
    for key, count in pairs(entry.items) do
        totals[key] = totals[key] - count
        if totals[key] == 0 then totals[key] = nil end
        holders[key][unit] = nil
        if not next(holders[key]) then holders[key] = nil end
    end
    index.contents[unit] = nil
end

local function record(index, unit, chest, force)
    forget(index, unit)
    if chest.to_be_deconstructed(force) then return end
    local items = {}
    for _, stack in ipairs(chest.get_inventory(defines.inventory.chest).get_contents()) do
        local key = key_of(stack)
        items[key] = (items[key] or 0) + stack.count
    end
    if not next(items) then return end
    local bucket = bucket_of(chest)
    index.totals[bucket] = index.totals[bucket] or {}
    index.holders[bucket] = index.holders[bucket] or {}
    local totals, holders = index.totals[bucket], index.holders[bucket]
    for key, count in pairs(items) do
        totals[key] = (totals[key] or 0) + count
        holders[key] = holders[key] or {}
        holders[key][unit] = chest
    end
    index.contents[unit] = {bucket = bucket, items = items}
end

local function join(index, chest, pole)
    local unit = chest.unit_number
    if not index.members[unit] then
        index.units[#index.units + 1] = unit
        index.slots[unit] = #index.units
    end
    index.members[unit] = {chest = chest, pole = pole}
end

local function leave(index, unit)
    forget(index, unit)
    local slot, last = index.slots[unit], index.units[#index.units]
    index.units[slot], index.slots[last] = last, slot
    index.units[#index.units] = nil
    index.slots[unit], index.members[unit] = nil, nil
end

local function refresh(index, parent, force)
    local parents = {}
    for _ = 1, refresh_budget do
        if #index.units == 0 then return end
        index.cursor = index.cursor % #index.units + 1
        local unit = index.units[index.cursor]
        local chest, pole = index.members[unit].chest, index.members[unit].pole
        local connected = pole.valid and pole.electric_network
        if connected then
            parents[pole.unit_number] = parents[pole.unit_number] or network_id(pole)
            connected = parents[pole.unit_number] == parent
        end
        if connected and chest.valid and chest.force == force then record(index, unit, chest, force)
        else leave(index, unit) end
    end
end

-- Chests have no electrical connection of their own; pole coverage defines membership.
-- Returns the index of the owner's nearest electrical network, whose totals lag the factory by one refresh cycle.
function supply.index(player)
    local surface, force = player.physical_surface, player.force
    storage.supply_grids = storage.supply_grids or {}
    local key = surface.index .. ":" .. force.index
    local grid = storage.supply_grids[key]
    if not grid then
        grid = {cursor = 1, networks = {}, refresh = 0}
        storage.supply_grids[key] = grid
    end
    -- Indexes outlive the pole list; refresh() drops chests whose poles left the network.
    -- The cursor carries over so a factory larger than one refresh period of scans is still covered.
    if game.tick >= grid.refresh then
        grid.poles, grid.refresh = surface.find_entities_filtered{type = "electric-pole", force = force}, game.tick + 300
        if grid.cursor > #grid.poles then grid.cursor = 1 end
    end
    local closest, distance
    for _, radius in ipairs{16, 64, 256} do
        for _, pole in ipairs(surface.find_entities_filtered{
            type = "electric-pole", force = force, position = player.physical_position, radius = radius}) do
            local p, owner = pole.position, player.physical_position
            local d = (p.x - owner.x)^2 + (p.y - owner.y)^2
            if pole.electric_network and (not distance or d < distance or d == distance and pole.unit_number < closest.unit_number) then
                closest, distance = pole, d
            end
        end
        if closest then break end
    end
    if not closest then
        for _, pole in ipairs(grid.poles) do
            if pole.valid and pole.electric_network then
                local p, owner = pole.position, player.physical_position
                local d = (p.x - owner.x)^2 + (p.y - owner.y)^2
                if not distance or d < distance or d == distance and pole.unit_number < closest.unit_number then closest, distance = pole, d end
            end
        end
    end
    if not closest then return end
    local function scan(pole)
        if not pole.valid or not pole.electric_network then return end
        local parent = network_id(pole)
        local index = grid.networks[parent]
        if not index then
            index = {members = {}, units = {}, slots = {}, cursor = 0, contents = {}, totals = {}, holders = {}}
            grid.networks[parent] = index
        end
        local p, radius = pole.position, pole.prototype.get_supply_area_distance(pole.quality)
        for _, chest in ipairs(surface.find_entities_filtered{force = force,
            type = {"container", "logistic-container", "infinity-container", "linked-container"},
            area = {{p.x - radius, p.y - radius}, {p.x + radius, p.y + radius}}}) do
            join(index, chest, pole)
        end
    end
    scan(closest)
    local parent = network_id(closest)
    -- Share bounded coverage and content scans across owners instead of rescanning the factory for each drone.
    if grid.tick ~= game.tick then
        grid.tick = game.tick
        for _ = 1, math.min(32, #grid.poles) do
            scan(grid.poles[grid.cursor])
            grid.cursor = grid.cursor % #grid.poles + 1
        end
    end
    local index = grid.networks[parent]
    if index.tick ~= game.tick then
        index.tick = game.tick
        refresh(index, parent, force)
    end
    return index
end

-- Indexed count of an item, leaving out chests of the logistics network that counts them natively.
function supply.count(index, item, network)
    local count, key, skip = 0, key_of(item), network and network.network_id
    for bucket, totals in pairs(index and index.totals or {}) do
        if bucket ~= skip then count = count + (totals[key] or 0) end
    end
    return count
end

-- Indexed contents keyed by "name:quality", leaving out the natively counted logistics network.
function supply.contents(index, network)
    local result, skip = {}, network and network.network_id
    for bucket, totals in pairs(index and index.totals or {}) do
        if bucket ~= skip then
            for key, count in pairs(totals) do result[key] = (result[key] or 0) + count end
        end
    end
    return result
end

-- Chests last seen holding an item, leaving out the natively served logistics network.
function supply.holders(index, item, network)
    local result, key, skip = {}, key_of(item), network and network.network_id
    for bucket, holders in pairs(index and index.holders or {}) do
        if bucket ~= skip then
            for _, chest in pairs(holders[key] or {}) do result[#result + 1] = chest end
        end
    end
    return result
end

-- Re-read a chest after the crew changed its contents, so the index never repeats a failed reservation.
function supply.touch(index, chest, force)
    local unit = chest.valid and chest.unit_number
    if index and unit and index.members[unit] then record(index, unit, chest, force) end
end

return supply
