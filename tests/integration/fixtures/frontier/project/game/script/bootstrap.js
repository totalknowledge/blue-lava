function on_init() {
    var active = bluelava.package_active_count();
    if (active < 1) {
        throw new Error("expected at least the base game package to be active");
    }
}
