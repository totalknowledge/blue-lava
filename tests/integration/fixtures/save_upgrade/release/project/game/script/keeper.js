// Plays version 1 for a few ticks, then saves. Positions are in centimetres in this version.
var TRANSFORM = "bluelava.scene.transform";
var tick = 0;
var gull = 0;

function find(domain, name) {
    for (var id = 1; id < 16; id++) {
        if (bluelava.entity_exists(domain, id) && bluelava.entity_name(domain, id) === name) {
            return id;
        }
    }
    throw new Error("no entity is named " + name);
}

function on_update() {
    tick += 1;
    var domain = bluelava.domain_find("harbor");
    if (tick === 1) {
        // The crate has been sold, a gull has landed, and the boat has moved.
        bluelava.entity_destroy(domain, find(domain, "Crate"));
        gull = bluelava.entity_create(domain);
        bluelava.component_set_number(domain, find(domain, "Boat"), TRANSFORM, "translationX", 725);
    } else if (tick === 2) {
        bluelava.component_attach(domain, gull, TRANSFORM);
    } else if (tick === 3) {
        bluelava.component_set_text(domain, gull, TRANSFORM, "authority", "gameplay");
        bluelava.component_set_number(domain, gull, TRANSFORM, "translationY", 1200);

        bluelava.persistence_set_integer("campaign", "coins", 120);
        bluelava.persistence_set_text("campaign", "season", "autumn");
        bluelava.persistence_script_set_text("campaign", "errand", "deliver-lamp");
        bluelava.persistence_script_set_integer("campaign", "visits", 3);
        bluelava.session_save_game("campaign", "evening", "Evening at the pier");
    }
}
