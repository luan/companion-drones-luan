-- Ingredients aboard a crafter can spoil before the craft completes (Gleba nutrients, eggs).
local function check(actual, expected, label)
    assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local function crafter_stone()
    for _, inventory in pairs(game.get_script_inventories("companion-drones-luan")["companion-drones-luan"] or {}) do
        if inventory.valid and inventory.get_item_count("stone") == 5 then return inventory end
    end
end

script.on_init(function()
    game.speed = 1000
    game.surfaces[1].request_to_generate_chunks({0, 0}, 2)
    game.surfaces[1].force_generate_chunk_requests()
end)

script.on_event(defines.events.on_tick, function(event)
    local player = game.get_player(1)
    if not player then return end
    if not player.character then player.create_character() end
    if not storage.started then
        local drone = player.surface.find_entities_filtered{name = "companion"}[1]
        if not drone then return end
        player.character.destructible = false
        player.teleport({0, 0})
        for _, entity in pairs(player.surface.find_entities_filtered{area = {{-20, -20}, {20, 20}}, force = {"neutral", "enemy"}}) do
            if entity.valid and entity.type ~= "resource" then entity.destroy() end
        end
        local tiles = {}
        for x = -20, 20 do for y = -20, 20 do tiles[#tiles + 1] = {name = "grass-1", position = {x, y}} end end
        player.surface.set_tiles(tiles)
        drone.teleport({2, 0})
        drone.grid.clear()
        drone.grid.put{name = "companion-roboport-mk3"}
        player.set_shortcut_toggled("companion-construction-toggle", true)
        player.get_main_inventory().clear()
        player.insert{name = "stone", count = 10}
        storage.furnace = assert(player.surface.create_entity{name = "entity-ghost", inner_name = "stone-furnace",
            position = {4, 0}, force = player.force})
        storage.started = event.tick
    end
    local elapsed = event.tick - storage.started
    if not storage.spoiled then
        local inventory = crafter_stone()
        if inventory then
            -- Stand-in for native spoilage: the planned ingredient becomes its spoil result mid-craft.
            inventory.remove{name = "stone", count = 5}
            inventory.insert{name = "spoilage", count = 5}
            storage.spoiled = event.tick
        end
        assert(elapsed < 600, "a crafter loads the furnace ingredients")
    elseif storage.done then return
    elseif not storage.furnace.valid and player.surface.count_entities_filtered{name = "companion-crafter"} == 0 then
        check(player.get_item_count("stone"), 0, "the retry consumes the remaining stone")
        check(player.get_item_count("spoilage"), 5, "spoiled ingredients return to the owner")
        log("COMPANION spoiled crafter ingredients PASS")
        log("COMPANION INTEGRATION PASS")
        storage.done = true
    else
        assert(event.tick - storage.spoiled < 1800, "the furnace is built after a spoiled craft")
    end
end)
