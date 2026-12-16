-- A large factory under one logistics network must not make construction searches stall the game.
local input = defines.inventory.crafter_input

local function check(actual, expected, label)
    assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local function create(surface, name, position, force)
    local inner_name = name == "entity-ghost" and "small-electric-pole" or nil
    return assert(surface.create_entity{name = name, inner_name = inner_name, position = position, force = force})
end

-- A wooden chest far beyond the work radius, covered by a pole on the owner's nearest electrical network.
local function distant_supply_chest(surface, force)
    local closest, distance
    for _, pole in ipairs(surface.find_entities_filtered{type = "electric-pole", force = force, position = {0, 0}, radius = 64}) do
        local d = pole.position.x ^ 2 + pole.position.y ^ 2
        if not distance or d < distance then closest, distance = pole, d end
    end
    for _, chest in ipairs(surface.find_entities_filtered{name = "wooden-chest", area = {{240, -128}, {304, 128}}}) do
        local p = chest.position
        for _, pole in ipairs(surface.find_entities_filtered{type = "electric-pole", area = {{p.x - 3.5, p.y - 3.5}, {p.x + 3.5, p.y + 3.5}}}) do
            if pole.electric_network_id == closest.electric_network_id then return chest end
        end
    end
end

script.on_init(function()
    game.speed = 1000
    game.surfaces[1].request_to_generate_chunks({0, 0}, 10)
    game.surfaces[1].force_generate_chunk_requests()
end)

script.on_event(defines.events.on_tick, function(event)
    local player = game.get_player(1)
    if not player then return end
    if not player.character then player.create_character() end
    if not storage.started then
        local drone = player.surface.find_entities_filtered{name = "companion"}[1]
        if not drone then return end
        local surface, force = player.surface, player.force
        player.character.destructible = false
        player.teleport({0, 0})
        player.set_shortcut_toggled("companion-construction-toggle", true)
        player.get_main_inventory().clear()
        for _, entity in pairs(surface.find_entities_filtered{area = {{-40, -40}, {40, 40}}, force = {"neutral", "enemy"}}) do
            if entity.valid and entity.type ~= "resource" then entity.destroy() end
        end
        local tiles = {}
        for x = -40, 40 do for y = -40, 40 do tiles[#tiles + 1] = {name = "grass-1", position = {x, y}} end end
        surface.set_tiles(tiles)
        drone.teleport({2, 0})
        drone.grid.clear()
        drone.grid.put{name = "companion-roboport-mk3"}
        -- One logistics network spans the owner and a factory of 16,000 chests beyond the work radius.
        local roboports = {}
        for x = 0, 288, 48 do for y = -106, 86, 48 do
            create(surface, "roboport", {x, y}, force)
            roboports[#roboports + 1] = {x, y}
        end end
        local function near_roboport(x, y)
            for _, p in ipairs(roboports) do
                if math.abs(x - p[1]) <= 3 and math.abs(y - p[2]) <= 3 then return true end
            end
        end
        for x = 48, 303 do for y = -128, 127 do
            if not near_roboport(x, y) then
                if x % 8 == 0 and y % 8 == 0 then create(surface, "medium-electric-pole", {x + 0.5, y + 0.5}, force)
                elseif x % 2 == 1 and y % 2 == 1 then create(surface, "wooden-chest", {x + 0.5, y + 0.5}, force) end
            end
        end end
        local supply = create(surface, "storage-chest", {4.5, -4.5}, force)
        supply.insert{name = "iron-plate", count = 1000}
        -- Assemblers ask construction robots for a full stack of ingredients.
        storage.assemblers = {}
        for i, y in ipairs{-3.5, 0.5, 4.5} do
            local assembler = create(surface, "assembling-machine-1", {-8.5, y}, force)
            assembler.set_recipe("iron-gear-wheel")
            surface.create_entity{name = "item-request-proxy", position = assembler.position, force = force,
                target = assembler, modules = {{id = {name = "iron-plate"},
                items = {in_inventory = {{inventory = input, stack = 0, count = 100}}}}}}
            storage.assemblers[i] = assembler
        end
        -- Construction stays pending without copper, so every search consults the supply chests.
        storage.ghost = create(surface, "entity-ghost", {8.5, 8.5}, force)
        storage.network = surface.find_logistic_network_by_position({0, 0}, force)
        log("COMPANION supply stress: " .. surface.count_entities_filtered{name = "wooden-chest"} .. " chests, network "
            .. tostring(storage.network and storage.network.valid and #storage.network.cells))
        storage.started = event.tick
        game.auto_save("supply-stress")
    end
    local elapsed = event.tick - storage.started
    if elapsed == 600 then
        for i, assembler in ipairs(storage.assemblers) do
            check(assembler.get_inventory(input).get_item_count("iron-plate"), 100, "assembler " .. i .. " receives its requested stack")
        end
        check(storage.ghost.valid, true, "construction without materials stays pending")
        log("COMPANION full stack item requests PASS")
        storage.far_chest = assert(distant_supply_chest(player.surface, player.force), "a distant chest shares the owner's electrical network")
        storage.far_chest.insert{name = "small-electric-pole", count = 1}
    elseif storage.far_chest and not storage.ghost.valid then
        check(storage.far_chest.get_item_count("small-electric-pole"), 0, "construction takes the pole from the distant chest")
        log("COMPANION distant electrical supply after " .. elapsed - 600 .. " ticks PASS")
        log("COMPANION INTEGRATION PASS")
        script.on_event(defines.events.on_tick, nil)
    else
        assert(elapsed < 600 + 3600, "the supply index finds an item added to a distant chest")
    end
end)
