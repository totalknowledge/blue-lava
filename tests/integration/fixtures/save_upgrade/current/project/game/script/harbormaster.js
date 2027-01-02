// Continues a version 1 save: checks what the migrations made of it, plays on and saves again.
var TRANSFORM = "bluelava.scene.transform";
var MATERIAL = "bluelava.scene.material";
var tick = 0;

function check(what, actual, expected) {
    if (actual !== expected) {
        throw new Error(what + " is " + actual + " instead of " + expected);
    }
}

function on_update() {
    tick += 1;
    if (tick !== 1) {
        return;
    }
    var visits = bluelava.persistence_script_get_integer("campaign", "visits");
    var played = visits - 3;
    var domain = bluelava.domain_find("bay");

    check("domain count", bluelava.domain_count(), 1);
    check("entity count", bluelava.entity_count(domain), 3);
    check("entity 1", bluelava.entity_name(domain, 1), "Keeper");
    check("entity 2", bluelava.entity_name(domain, 2), "Boat");
    check("sold crate", bluelava.entity_exists(domain, 3), 0);
    check("keeper's place", bluelava.component_get_number(domain, 1, TRANSFORM, "translationX"), 1);
    check("boat's place", bluelava.component_get_number(domain, 2, TRANSFORM, "translationX"), 7.25 + played);
    check("boat's depth", bluelava.component_get_number(domain, 2, TRANSFORM, "translationY"), -0.5);
    check("boat's red", bluelava.component_get_number(domain, 2, MATERIAL, "baseColorRed"), 0.5);
    check("boat's blue", bluelava.component_get_number(domain, 2, MATERIAL, "baseColorBlue"), 0);
    check("gull's height", bluelava.component_get_number(domain, 4, TRANSFORM, "translationY"), 12);
    check("money", bluelava.persistence_get_integer("campaign", "money"), 120 + 5 * played);
    check("reputation", bluelava.persistence_get_integer("campaign", "reputation"), 10);
    check("old coins", bluelava.persistence_has("campaign", "coins"), 0);
    check("old season", bluelava.persistence_has("campaign", "season"), 0);
    check("quest", bluelava.persistence_script_get_text("campaign", "quest"), "deliver-lamp");

    bluelava.component_set_number(domain, 2, TRANSFORM, "translationX", 8.25 + played);
    bluelava.persistence_set_integer("campaign", "money", 125 + 5 * played);
    bluelava.persistence_script_set_integer("campaign", "visits", visits + 1);
    bluelava.session_save_game("campaign", "morning", "Morning in the bay");
}
