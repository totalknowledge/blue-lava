// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.ui_test;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.manifest : ConfigurationEntry, ConfigurationLayer, ConfigurationScope,
    ConfigurationSettingPolicy, ManifestStatus;
import bluelava.core.modules;
import bluelava.core.resource;
import bluelava.core.scripting;
import bluelava.core.type_registry;
import bluelava.core.types;
import bluelava.modules.input.api;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleDescriptor;
import bluelava.modules.ui.api;
import bluelava.modules.ui.binding;
import bluelava.modules.ui.events;
import bluelava.modules.ui.manager;
import bluelava.modules.ui.script;
import bluelava.sulfur.native;
import core.stdc.string : strlen;
import std.algorithm.mutation : remove;
import std.algorithm.searching : canFind, countUntil;
import std.string : indexOf, toLower;

@Component("bluelava.test.ui.player")
private struct UiTestPlayer
{
    @Editable
    long score = 0;

    @Editable
    double volume = 0.5;

    @Editable
    bool paused = false;

    @Editable
    string command;
}

private final class UiTestModule : EngineModule {}

/// An in-memory provider standing in for a UI toolkit, so the library-neutral parts are tested
/// without a window or Vulkan device.
private class FakeUi : UiCapability, UiControlStacking
{
    static struct Control
    {
        UiControlKind kind;
        string identifier;
        string text;
        double value = 0;
        bool enabled = true;
        bool visible = true;
        bool selected;
        int stackingOrder;
        UiControlHandle parent;
        UiControlHandle[] children;
        size_t selAnchor;
        size_t selCaret;
        UiDropdownItem[] dropdownItems;
        ulong selectedDropdownId;
        bool dropdownOpen;
        string dropdownQuery;
        bool modalOpen;
        UiModalActionDescription[] modalActions;
        UiCollectionItem[] collectionItems;
        ulong[] collectionSelected;
        bool[ulong] collectionExpanded;
        string collectionFilter;
        UiControlHandle[] tabPanes;
        UiControlHandle selectedTabPane;
        double splitterSize = 100;
        bool splitterCollapsed;
        double scrollX = 0, scrollY = 0;
        UiProgressConfig progressCfg;
        UiAccessibilityInfo a11y;
    }

    static struct Group
    {
        string identifier;
        UiSelectionPolicy policy;
        bool multiple;
        UiControlHandle[] members;
        UiControlHandle[] selected;
    }

    Control[ulong] controls;
    Group[ulong] groups;
    UiControlListener[] listeners;
    UiEventListener[] eventListeners;
    ulong next = 1;
    ulong nextGroup = 1;
    size_t setTextCalls;
    UiTheme activeTheme = UiTheme.dark;
    bool animations = true;
    UiControlHandle focused;

    UiStatus createControl(UiControlHandle parent, const UiControlDescription description,
        out UiControlHandle control, out UiFailure failure)
    {
        UiStatus status = validateUiDescription(description, failure);
        if (status != UiStatus.success)
            return status;
        if (parent.isValid() && ((parent.value in controls) is null || !isContainer(controls[parent.value].kind)))
            return UiStatus.controlNotFound;
        control = UiControlHandle(next++);
        Control c;
        c.kind = description.kind;
        c.identifier = description.identifier;
        c.text = description.text;
        c.value = description.value;
        c.enabled = description.enabled;
        c.visible = description.visible;
        c.selected = description.selected;
        c.stackingOrder = description.stackingOrder;
        c.parent = parent;
        c.dropdownItems = description.dropdownItems.dup;
        c.selectedDropdownId = description.selectedItemId;
        c.modalOpen = description.modal.openInitially;
        c.modalActions = description.modalActions.dup;
        c.progressCfg = description.progress;
        foreach (ref it; description.collectionItems)
            c.collectionItems ~= UiCollectionItem(it.id, it.parentId, it.value, it.text, it.icon, it.image, it.extent, it.flags);
        c.a11y.name = description.accessibilityName.length != 0 ? description.accessibilityName : description.identifier;
        c.a11y.description = description.accessibilityDescription;
        c.a11y.enabled = description.enabled;
        c.a11y.visible = description.visible;
        controls[control.value] = c;
        if (parent.isValid())
            controls[parent.value].children ~= control;
        if (description.selectionGroup.length != 0)
        {
            auto gh = findSelectionGroup(description.selectionGroup);
            if (gh.isValid())
                addToSelectionGroup(gh, control);
        }
        foreach (child; description.children)
        {
            UiControlHandle built;
            status = createControl(control, child, built, failure);
            if (status != UiStatus.success)
                return status;
            if (description.kind == UiControlKind.tabs)
                controls[control.value].tabPanes ~= built;
        }
        foreach (child; description.modalHeader) { UiControlHandle b; createControl(control, child, b, failure); }
        foreach (child; description.modalBody) { UiControlHandle b; createControl(control, child, b, failure); }
        foreach (child; description.modalFooter) { UiControlHandle b; createControl(control, child, b, failure); }
        return UiStatus.success;
    }

    bool destroyControl(UiControlHandle control)
    {
        auto found = control.value in controls;
        if (found is null)
            return false;
        foreach (child; found.children.dup)
            destroyControl(child);
        return controls.remove(control.value);
    }

    UiControlHandle findControl(string identifier)
    {
        foreach (handle, control; controls)
            if (control.identifier == identifier)
                return UiControlHandle(handle);
        return UiControlHandle.init;
    }

    UiStatus controlKind(UiControlHandle control, out UiControlKind kind)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        kind = controls[control.value].kind;
        return UiStatus.success;
    }

    UiStatus setText(UiControlHandle control, string text)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        ++setTextCalls;
        controls[control.value].text = text;
        return UiStatus.success;
    }

    UiStatus text(UiControlHandle control, out string outText)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        outText = controls[control.value].text;
        return UiStatus.success;
    }

    UiStatus setValue(UiControlHandle control, double value)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        controls[control.value].value = value;
        if (controls[control.value].kind == UiControlKind.progress)
            controls[control.value].progressCfg.value = value;
        return UiStatus.success;
    }

    UiStatus value(UiControlHandle control, out double value)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        value = controls[control.value].value;
        return UiStatus.success;
    }

    UiStatus setEnabled(UiControlHandle control, bool enabled)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        controls[control.value].enabled = enabled;
        return UiStatus.success;
    }

    UiStatus setVisible(UiControlHandle control, bool visible)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        controls[control.value].visible = visible;
        return UiStatus.success;
    }

    UiStatus setStackingOrder(UiControlHandle control, int order)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        controls[control.value].stackingOrder = order;
        return UiStatus.success;
    }

    UiStatus setTheme(UiTheme theme) { activeTheme = theme; return UiStatus.success; }
    UiStatus setAnimationsEnabled(bool en) { animations = en; return UiStatus.success; }
    UiStatus setNaturalScrolling(bool) { return UiStatus.success; }

    UiStatus setSelected(UiControlHandle control, bool sel)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        controls[control.value].selected = sel;
        return UiStatus.success;
    }

    UiStatus isSelected(UiControlHandle control, out bool sel)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        sel = controls[control.value].selected;
        return UiStatus.success;
    }

    UiStatus focusControl(UiControlHandle control) { focused = control; return UiStatus.success; }
    UiStatus focusedControl(out UiControlHandle control) { control = focused; return UiStatus.success; }
    UiStatus setStyle(UiControlHandle control, const UiStyle style)
    {
        return (control.value in controls) is null ? UiStatus.controlNotFound : UiStatus.success;
    }

    UiSkinDescription[][ulong] skins;

    UiStatus setSkins(UiControlHandle control, const UiSkinDescription[] next)
    {
        if ((control.value in controls) is null)
            return UiStatus.controlNotFound;
        skins[control.value] = next.dup;
        return UiStatus.success;
    }

    UiStatus setAccessibility(UiControlHandle control, string name, string desc)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        controls[control.value].a11y.name = name;
        controls[control.value].a11y.description = desc;
        return UiStatus.success;
    }

    UiStatus getAccessibility(UiControlHandle control, out UiAccessibilityInfo info)
    {
        if ((control.value in controls) is null) return UiStatus.controlNotFound;
        info = controls[control.value].a11y;
        return UiStatus.success;
    }

    UiStatus createSelectionGroup(const UiSelectionGroupDescription desc,
        out UiSelectionGroupHandle group, out UiFailure failure)
    {
        group = UiSelectionGroupHandle(nextGroup++);
        groups[group.value] = Group(desc.identifier, desc.policy, desc.multiple);
        return UiStatus.success;
    }

    bool destroySelectionGroup(UiSelectionGroupHandle group) { return groups.remove(group.value); }

    UiSelectionGroupHandle findSelectionGroup(string id)
    {
        foreach (h, ref g; groups) if (g.identifier == id) return UiSelectionGroupHandle(h);
        return UiSelectionGroupHandle.init;
    }

    UiStatus addToSelectionGroup(UiSelectionGroupHandle group, UiControlHandle control)
    {
        auto g = group.value in groups;
        if (g is null || (control.value in controls) is null) return UiStatus.controlNotFound;
        if (!g.members.canFind(control)) g.members ~= control;
        return UiStatus.success;
    }

    UiStatus removeFromSelectionGroup(UiSelectionGroupHandle group, UiControlHandle control)
    {
        auto g = group.value in groups;
        if (g is null) return UiStatus.controlNotFound;
        auto idx = g.members.countUntil(control);
        if (idx >= 0) g.members = g.members.remove(idx);
        return UiStatus.success;
    }

    UiStatus selectInGroup(UiSelectionGroupHandle group, UiControlHandle control)
    {
        auto g = group.value in groups;
        if (g is null || (control.value in controls) is null) return UiStatus.controlNotFound;
        if (!g.multiple)
        {
            foreach (m; g.members) controls[m.value].selected = (m == control);
            g.selected = [control];
        }
        else
        {
            controls[control.value].selected = true;
            if (!g.selected.canFind(control)) g.selected ~= control;
        }
        return UiStatus.success;
    }

    UiStatus clearSelectionGroup(UiSelectionGroupHandle group)
    {
        auto g = group.value in groups;
        if (g is null) return UiStatus.controlNotFound;
        foreach (m; g.members) controls[m.value].selected = false;
        g.selected = null;
        return UiStatus.success;
    }

    UiControlHandle groupSelectedControl(UiSelectionGroupHandle group)
    {
        auto g = group.value in groups;
        return (g !is null && g.selected.length != 0) ? g.selected[0] : UiControlHandle.init;
    }

    UiControlHandle[] groupSelectedControls(UiSelectionGroupHandle group)
    {
        auto g = group.value in groups;
        return g !is null ? g.selected.dup : null;
    }

    UiStatus setTextRanges(UiControlHandle c, const UiTextRange[] ranges)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        return UiStatus.success;
    }

    UiStatus setTextSelection(UiControlHandle c, size_t a, size_t b)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        controls[c.value].selAnchor = a;
        controls[c.value].selCaret = b;
        return UiStatus.success;
    }

    UiStatus getTextSelection(UiControlHandle c, out size_t a, out size_t b)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        a = controls[c.value].selAnchor;
        b = controls[c.value].selCaret;
        return UiStatus.success;
    }

    UiStatus setDropdownItems(UiControlHandle c, const UiDropdownItem[] items)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        controls[c.value].dropdownItems = items.dup;
        return UiStatus.success;
    }

    UiStatus setDropdownItemChecked(UiControlHandle c, ulong itemId, bool checked)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        foreach (ref it; controls[c.value].dropdownItems)
            if (it.id == itemId)
                it.flags = checked ? (it.flags | UiDropdownItemFlag.checked) : (it.flags & ~UiDropdownItemFlag.checked);
        return UiStatus.success;
    }

    UiStatus selectDropdownItem(UiControlHandle c, ulong itemId)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        controls[c.value].selectedDropdownId = itemId;
        return UiStatus.success;
    }

    UiStatus dropdownSelection(UiControlHandle c, out UiDropdownChoice choice)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        choice.itemId = controls[c.value].selectedDropdownId;
        foreach (ref it; controls[c.value].dropdownItems)
            if (it.id == choice.itemId) { choice.label = it.label; choice.value = it.value; }
        return UiStatus.success;
    }

    UiStatus openDropdown(UiControlHandle c) { if ((c.value in controls) is null) return UiStatus.controlNotFound; controls[c.value].dropdownOpen = true; return UiStatus.success; }
    UiStatus closeDropdown(UiControlHandle c) { if ((c.value in controls) is null) return UiStatus.controlNotFound; controls[c.value].dropdownOpen = false; return UiStatus.success; }
    bool isDropdownOpen(UiControlHandle c) { return (c.value in controls) !is null && controls[c.value].dropdownOpen; }
    UiStatus setDropdownQuery(UiControlHandle c, string q) { if ((c.value in controls) is null) return UiStatus.controlNotFound; controls[c.value].dropdownQuery = q; return UiStatus.success; }
    UiStatus dropdownQuery(UiControlHandle c, out string q) { if ((c.value in controls) is null) return UiStatus.controlNotFound; q = controls[c.value].dropdownQuery; return UiStatus.success; }
    UiStatus supplyDropdownItems(UiControlHandle c, ulong reqId, const UiDropdownItem[] items) { return setDropdownItems(c, items); }

    UiStatus openModal(UiControlHandle m) { if ((m.value in controls) is null) return UiStatus.controlNotFound; controls[m.value].modalOpen = true; return UiStatus.success; }
    UiStatus closeModal(UiControlHandle m, UiModalCloseReason r = UiModalCloseReason.programmatic) { if ((m.value in controls) is null) return UiStatus.controlNotFound; controls[m.value].modalOpen = false; return UiStatus.success; }
    bool isModalOpen(UiControlHandle m) { return (m.value in controls) !is null && controls[m.value].modalOpen; }
    UiStatus addModalAction(UiControlHandle m, const UiModalActionDescription a) { if ((m.value in controls) is null) return UiStatus.controlNotFound; controls[m.value].modalActions ~= a; return UiStatus.success; }

    UiStatus insertCollectionItem(UiControlHandle c, const UiCollectionItem it)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        controls[c.value].collectionItems ~= UiCollectionItem(it.id, it.parentId, it.value, it.text, it.icon, it.image, it.extent, it.flags);
        return UiStatus.success;
    }

    UiStatus updateCollectionItem(UiControlHandle c, const UiCollectionItem it)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        foreach (ref existing; controls[c.value].collectionItems)
            if (existing.id == it.id) existing.text = it.text;
        return UiStatus.success;
    }

    UiStatus removeCollectionItem(UiControlHandle c, ulong id)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        UiCollectionItem[] kept;
        foreach (ref it; controls[c.value].collectionItems) if (it.id != id) kept ~= it;
        controls[c.value].collectionItems = kept;
        return UiStatus.success;
    }

    UiStatus moveCollectionItem(UiControlHandle c, ulong id, ulong parentId, ulong beforeId)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        foreach (ref it; controls[c.value].collectionItems) if (it.id == id) it.parentId = parentId;
        return UiStatus.success;
    }

    UiStatus selectCollectionItem(UiControlHandle c, ulong id, bool sel)
    {
        if ((c.value in controls) is null) return UiStatus.controlNotFound;
        auto idx = controls[c.value].collectionSelected.countUntil(id);
        if (sel && idx < 0) controls[c.value].collectionSelected ~= id;
        if (!sel && idx >= 0) controls[c.value].collectionSelected = controls[c.value].collectionSelected.remove(idx);
        return UiStatus.success;
    }

    bool isCollectionItemSelected(UiControlHandle c, ulong id)
    {
        return (c.value in controls) !is null && controls[c.value].collectionSelected.canFind(id);
    }

    ulong[] collectionSelectedItems(UiControlHandle c)
    {
        return (c.value in controls) !is null ? controls[c.value].collectionSelected.dup : null;
    }

    UiStatus expandCollectionItem(UiControlHandle c, ulong id, bool exp) { if ((c.value in controls) is null) return UiStatus.controlNotFound; controls[c.value].collectionExpanded[id] = exp; return UiStatus.success; }
    UiStatus expandAllCollectionItems(UiControlHandle c, bool exp) { if ((c.value in controls) is null) return UiStatus.controlNotFound; foreach (ref it; controls[c.value].collectionItems) controls[c.value].collectionExpanded[it.id] = exp; return UiStatus.success; }
    UiStatus scrollCollectionToItem(UiControlHandle c, ulong id) { return (c.value in controls) is null ? UiStatus.controlNotFound : UiStatus.success; }
    UiStatus filterCollection(UiControlHandle c, string q) { if ((c.value in controls) is null) return UiStatus.controlNotFound; controls[c.value].collectionFilter = toLower(q); return UiStatus.success; }
    UiStatus sortCollection(UiControlHandle c, bool asc) { return (c.value in controls) is null ? UiStatus.controlNotFound : UiStatus.success; }
    size_t collectionVisibleCount(UiControlHandle c)
    {
        if ((c.value in controls) is null) return 0;
        string q = controls[c.value].collectionFilter;
        if (q.length == 0) return controls[c.value].collectionItems.length;
        size_t n = 0;
        foreach (ref it; controls[c.value].collectionItems) if (toLower(it.text).indexOf(q) >= 0) ++n;
        return n;
    }

    UiStatus insertTab(UiControlHandle t, UiControlHandle p, size_t pos, const UiTabItemConfig cfg) { if ((t.value in controls) is null) return UiStatus.controlNotFound; controls[t.value].tabPanes ~= p; return UiStatus.success; }
    UiStatus removeTab(UiControlHandle t, UiControlHandle p) { if ((t.value in controls) is null) return UiStatus.controlNotFound; auto idx = controls[t.value].tabPanes.countUntil(p); if (idx >= 0) controls[t.value].tabPanes = controls[t.value].tabPanes.remove(idx); return UiStatus.success; }
    UiStatus moveTab(UiControlHandle t, UiControlHandle p, size_t pos) { return (t.value in controls) is null ? UiStatus.controlNotFound : UiStatus.success; }
    UiStatus selectTab(UiControlHandle t, UiControlHandle p) { if ((t.value in controls) is null) return UiStatus.controlNotFound; controls[t.value].selectedTabPane = p; return UiStatus.success; }
    UiControlHandle selectedTab(UiControlHandle t) { return (t.value in controls) !is null ? controls[t.value].selectedTabPane : UiControlHandle.init; }
    UiStatus resizeSplitter(UiControlHandle s, double sz) { if ((s.value in controls) is null) return UiStatus.controlNotFound; controls[s.value].splitterSize = sz; return UiStatus.success; }
    UiStatus collapseSplitter(UiControlHandle s, bool f) { if ((s.value in controls) is null) return UiStatus.controlNotFound; controls[s.value].splitterCollapsed = true; return UiStatus.success; }
    UiStatus restoreSplitter(UiControlHandle s) { if ((s.value in controls) is null) return UiStatus.controlNotFound; controls[s.value].splitterCollapsed = false; return UiStatus.success; }
    UiStatus resetSplitter(UiControlHandle s) { if ((s.value in controls) is null) return UiStatus.controlNotFound; controls[s.value].splitterSize = 100; controls[s.value].splitterCollapsed = false; return UiStatus.success; }
    UiStatus setPaneScroll(UiControlHandle p, double x, double y) { if ((p.value in controls) is null) return UiStatus.controlNotFound; controls[p.value].scrollX = x; controls[p.value].scrollY = y; return UiStatus.success; }
    UiStatus getPaneScroll(UiControlHandle p, out double x, out double y, out double mx, out double my) { if ((p.value in controls) is null) return UiStatus.controlNotFound; x = controls[p.value].scrollX; y = controls[p.value].scrollY; mx = 500; my = 500; return UiStatus.success; }

    UiStatus configureProgress(UiControlHandle p, const UiProgressConfig cfg) { if ((p.value in controls) is null) return UiStatus.controlNotFound; controls[p.value].progressCfg = cfg; controls[p.value].value = cfg.value; return UiStatus.success; }
    UiStatus progressConfig(UiControlHandle p, out UiProgressConfig cfg) { if ((p.value in controls) is null) return UiStatus.controlNotFound; cfg = controls[p.value].progressCfg; return UiStatus.success; }

    void addListener(UiControlListener listener) { listeners ~= listener; }
    void removeListener(UiControlListener listener)
    {
        UiControlListener[] kept;
        foreach (existing; listeners) if (existing !is listener) kept ~= existing;
        listeners = kept;
    }

    void addEventListener(UiEventListener listener) { eventListeners ~= listener; }
    void removeEventListener(UiEventListener listener)
    {
        UiEventListener[] kept;
        foreach (existing; eventListeners) if (existing !is listener) kept ~= existing;
        eventListeners = kept;
    }

    /// What the toolkit does when the user changes a control.
    void userChanges(UiControlHandle control, UiControlChangeKind kind, double value)
    {
        if (kind == UiControlChangeKind.valueChanged)
            controls[control.value].value = value;
        foreach (listener; listeners)
            listener.controlChanged(control, kind, value);
    }

    void emitTyped(const UiEvent ev)
    {
        foreach (listener; eventListeners)
            listener.onUiEvent(ev);
    }
}

private struct Fixture
{
    EngineContext context;
    Domain domain;
    Entity entity;
    FakeUi ui;
    UiBindings bindings;
    enum playerType = "bluelava.test.ui.player";
    enum domainIdentifier = "bluelava.test.ui.domain";

    static Fixture create()
    {
        Fixture fixture;
        fixture.context = EngineContext.create(EngineConfig.init);
        ModuleDescriptor descriptor;
        descriptor.identifier = "bluelava.test.ui-module";
        descriptor.displayName = "UI Test Module";
        descriptor.description = "Owns UI test component types";
        descriptor.semanticVersion = ModuleVersion(1, 0, 0);
        descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
        descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
        descriptor.instanceFactory = () => cast(EngineModule) new UiTestModule();
        assert(fixture.context.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
        assert(fixture.context.modules().activateModule(descriptor.identifier) == ModuleActivationStatus.success);
        assert(fixture.context.types().register!UiTestPlayer(descriptor.identifier) ==
            TypeRegistrationStatus.success);

        DomainConfig domainConfig;
        domainConfig.identifier = domainIdentifier;
        domainConfig.name = "UI Test Domain";
        domainConfig.description = "UI binding test domain";
        domainConfig.stepMode = DomainStepMode.manual;
        assert(fixture.context.domains().create(domainConfig, fixture.domain) == DomainStatus.success);
        assert(fixture.domain.entities().create(EntityConfig.init, fixture.entity) == EntityStatus.success);
        assert(fixture.domain.components().attachRaw(fixture.entity.id(), playerType) == ComponentStatus.success);

        fixture.ui = new FakeUi();
        fixture.bindings = new UiBindings(fixture.context, fixture.ui);
        return fixture;
    }

    void destroy()
    {
        bindings.destroy();
        context.destroy();
    }

    UiPropertyTarget target(string property)
    {
        return UiPropertyTarget(domainIdentifier, entity.id(), playerType, property);
    }

    UiControlHandle control(UiControlKind kind, string identifier)
    {
        UiControlDescription description;
        description.kind = kind;
        description.identifier = identifier;
        if (kind == UiControlKind.slider)
            description.maximum = 1;
        UiControlHandle handle;
        UiFailure failure;
        assert(ui.createControl(UiControlHandle.init, description, handle, failure) == UiStatus.success,
            failure.describe());
        return handle;
    }

    PropertyValue property(string name)
    {
        PropertyValue value;
        assert(domain.components().getProperty(entity.id(), playerType, name, value) == ComponentStatus.success);
        return value;
    }

    void setProperty(string name, PropertyValue value)
    {
        assert(domain.components().setProperty(entity.id(), playerType, name, value) == ComponentStatus.success);
    }
}

// Descriptions are validated before any toolkit sees them.
unittest
{
    UiControlDescription menu;
    menu.kind = UiControlKind.column;
    menu.identifier = "menu";
    UiControlDescription start;
    start.kind = UiControlKind.button;
    start.identifier = "start";
    start.text = "Start";
    UiControlDescription volume;
    volume.kind = UiControlKind.slider;
    volume.identifier = "volume";
    volume.maximum = 1;
    volume.step = 0.1;
    menu.children = [start, volume];
    UiFailure failure;
    assert(validateUiDescription(menu, failure) == UiStatus.success);

    UiControlDescription duplicate = menu;
    duplicate.children = [start, start];
    assert(validateUiDescription(duplicate, failure) == UiStatus.duplicateIdentifier);
    assert(failure.control == "start");

    UiControlDescription childOfButton = start;
    childOfButton.children = [volume];
    assert(validateUiDescription(childOfButton, failure) == UiStatus.invalidDescription);

    UiControlDescription emptyRange = volume;
    emptyRange.minimum = 1;
    assert(validateUiDescription(emptyRange, failure) == UiStatus.invalidDescription);
    assert(failure.describe() == "ui control 'volume': invalid description: " ~
        "a slider needs minimum < maximum, a non-negative step and a value in range");

    UiControlDescription notANumber = menu;
    notANumber.gap = double.nan;
    assert(validateUiDescription(notANumber, failure) == UiStatus.invalidDescription);

    UiControlDescription halfChecked;
    halfChecked.kind = UiControlKind.checkbox;
    halfChecked.value = 0.5;
    assert(validateUiDescription(halfChecked, failure) == UiStatus.invalidDescription);

    UiControlDescription password;
    password.kind = UiControlKind.textField;
    password.identifier = "api-key";
    password.textField.password = true;
    assert(validateUiDescription(password, failure) == UiStatus.success);
    password.textField.multiline = true;
    assert(validateUiDescription(password, failure) == UiStatus.invalidDescription);
    assert(failure.describe() == "ui control 'api-key': invalid description: " ~
        "a password text field cannot be multiline");
}

// Displayed properties reach their controls once per change, as text or as values.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    UiControlHandle score = fixture.control(UiControlKind.label, "score");
    UiControlHandle volume = fixture.control(UiControlKind.slider, "volume");
    UiControlHandle paused = fixture.control(UiControlKind.checkbox, "paused");

    UiBindingHandle handle;
    assert(fixture.bindings.bind(UiBindingDescription(score, fixture.target("score"),
        UiBindingDirection.display), handle) == UiBindingStatus.success);
    assert(fixture.bindings.bind(UiBindingDescription(volume, fixture.target("volume"),
        UiBindingDirection.display), handle) == UiBindingStatus.success);
    assert(fixture.bindings.bind(UiBindingDescription(paused, fixture.target("paused"),
        UiBindingDirection.display), handle) == UiBindingStatus.success);

    fixture.bindings.synchronize();
    assert(fixture.ui.controls[score.value].text == "0");
    assert(fixture.ui.controls[volume.value].value == 0.5);
    assert(fixture.ui.controls[paused.value].value == 0);

    size_t pushed = fixture.ui.setTextCalls;
    fixture.bindings.synchronize();
    assert(fixture.ui.setTextCalls == pushed);

    PropertyValue scored;
    scored.kind = PropertyValueKind.signedInteger;
    scored.signedValue = 42;
    fixture.setProperty("score", scored);
    PropertyValue pause;
    pause.kind = PropertyValueKind.boolean;
    pause.booleanValue = true;
    fixture.setProperty("paused", pause);
    fixture.bindings.synchronize();
    assert(fixture.ui.controls[score.value].text == "42");
    assert(fixture.ui.controls[paused.value].value == 1);
}

// User changes write bound properties; buttons write their activation value.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    UiControlHandle volume = fixture.control(UiControlKind.slider, "volume");
    UiControlHandle paused = fixture.control(UiControlKind.checkbox, "paused");
    UiControlHandle start = fixture.control(UiControlKind.button, "start");

    UiBindingHandle handle;
    assert(fixture.bindings.bind(UiBindingDescription(volume, fixture.target("volume"),
        UiBindingDirection.both), handle) == UiBindingStatus.success);
    assert(fixture.bindings.bind(UiBindingDescription(paused, fixture.target("paused"),
        UiBindingDirection.edit), handle) == UiBindingStatus.success);
    PropertyValue command;
    command.kind = PropertyValueKind.string;
    command.stringValue = "start";
    assert(fixture.bindings.bind(UiBindingDescription(start, fixture.target("command"),
        UiBindingDirection.edit, command), handle) == UiBindingStatus.success);

    fixture.ui.userChanges(volume, UiControlChangeKind.valueChanged, 0.8);
    fixture.ui.userChanges(paused, UiControlChangeKind.valueChanged, 1);
    fixture.ui.userChanges(start, UiControlChangeKind.activated, 0);
    assert(fixture.property("volume").floatingValue == 0.8);
    assert(fixture.property("paused").booleanValue);
    assert(fixture.property("command").stringValue == "start");

    // The slider already shows what the user chose, so nothing is pushed back.
    fixture.ui.controls[volume.value].value = -1;
    fixture.bindings.synchronize();
    assert(fixture.ui.controls[volume.value].value == -1);
}

// Bindings refuse what cannot work, and end with their control or domain.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    UiControlHandle score = fixture.control(UiControlKind.label, "score");
    UiControlHandle start = fixture.control(UiControlKind.button, "start");
    UiControlHandle column = fixture.control(UiControlKind.column, "column");
    UiControlHandle slider = fixture.control(UiControlKind.slider, "slider");

    UiBindingHandle handle;
    assert(fixture.bindings.bind(UiBindingDescription(score, fixture.target("score"),
        UiBindingDirection.edit), handle) == UiBindingStatus.unsupportedDirection);
    assert(fixture.bindings.bind(UiBindingDescription(column, fixture.target("score"),
        UiBindingDirection.display), handle) == UiBindingStatus.unsupportedDirection);
    assert(fixture.bindings.bind(UiBindingDescription(slider, fixture.target("command"),
        UiBindingDirection.display), handle) == UiBindingStatus.unsupportedDirection);
    assert(fixture.bindings.bind(UiBindingDescription(start, fixture.target("score"),
        UiBindingDirection.edit), handle) == UiBindingStatus.invalidActivationValue);
    assert(fixture.bindings.bind(UiBindingDescription(score, fixture.target("missing"),
        UiBindingDirection.display), handle) == UiBindingStatus.propertyNotFound);
    UiPropertyTarget elsewhere = fixture.target("score");
    elsewhere.domainIdentifier = "bluelava.test.ui.missing";
    assert(fixture.bindings.bind(UiBindingDescription(score, elsewhere,
        UiBindingDirection.display), handle) == UiBindingStatus.domainNotFound);
    assert(fixture.bindings.bind(UiBindingDescription(UiControlHandle(999), fixture.target("score"),
        UiBindingDirection.display), handle) == UiBindingStatus.controlNotFound);

    assert(fixture.bindings.bind(UiBindingDescription(score, fixture.target("score"),
        UiBindingDirection.display), handle) == UiBindingStatus.success);
    assert(fixture.bindings.bindingsOf(score) == [handle]);
    fixture.ui.destroyControl(score);
    fixture.bindings.synchronize();
    assert(fixture.bindings.bindingsOf(score).length == 0);
    assert(!fixture.bindings.unbind(handle));
}

private sulfur_embed_value integerValue(long value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_I64;
    result.as.i64 = value;
    return result;
}

private sulfur_embed_value floatingValue(double value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_F64;
    result.as.f64 = value;
    return result;
}

private sulfur_embed_value textValue(string value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_STRING;
    result.as.string.data = value.ptr;
    result.as.string.size = value.length;
    return result;
}

private struct ScriptCallResult
{
    sulfur_status status;
    sulfur_embed_value value;
    sulfur_embed_diagnostic diagnostic;

    string message() const
    {
        return diagnostic.message[0 .. strlen(diagnostic.message.ptr)].idup;
    }
}

private ScriptCallResult invoke(ScriptFunction[] functions, string name, sulfur_embed_value[] arguments...)
{
    foreach (function_; functions)
    {
        if (function_.name == name)
        {
            ScriptCallResult result;
            result.status = function_.call(null, null, arguments.ptr, arguments.length,
                &result.value, &result.diagnostic, function_.user);
            return result;
        }
    }
    assert(false, "unknown script function " ~ name);
}

// Scripts build an interface and bind it to gameplay state through the ui surface.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    ScriptFunction[] functions = new ScriptUiApi(fixture.context, fixture.ui, fixture.bindings).functions();
    foreach (function_; functions)
        assert(function_.surface == ScriptApiSurface.ui);

    ScriptCallResult menu = invoke(functions, "ui_create", integerValue(0), textValue("column"),
        textValue("menu"), textValue(""));
    assert(menu.status == SULFUR_STATUS_SUCCESS, menu.message);
    ScriptCallResult start = invoke(functions, "ui_create", menu.value, textValue("button"),
        textValue("start"), textValue("Start"));
    assert(start.status == SULFUR_STATUS_SUCCESS, start.message);
    ScriptCallResult score = invoke(functions, "ui_create", menu.value, textValue("label"),
        textValue("score"), textValue(""));
    assert(score.status == SULFUR_STATUS_SUCCESS, score.message);
    assert(invoke(functions, "ui_find", textValue("start")).value.as.i64 == start.value.as.i64);

    ScriptCallResult unknown = invoke(functions, "ui_create", integerValue(0), textValue("dial"),
        textValue(""), textValue(""));
    assert(unknown.status != SULFUR_STATUS_SUCCESS);
    assert(unknown.message == "ui_create: unknown control kind dial");

    sulfur_embed_value domainId = integerValue(cast(long) fixture.domain.id());
    sulfur_embed_value entityId = integerValue(cast(long) fixture.entity.id());
    ScriptCallResult shown = invoke(functions, "ui_bind", score.value, domainId, entityId,
        textValue(Fixture.playerType), textValue("score"), textValue("display"));
    assert(shown.status == SULFUR_STATUS_SUCCESS, shown.message);
    ScriptCallResult pressed = invoke(functions, "ui_bind", start.value, domainId, entityId,
        textValue(Fixture.playerType), textValue("command"), textValue("edit"), textValue("start"));
    assert(pressed.status == SULFUR_STATUS_SUCCESS, pressed.message);

    fixture.bindings.synchronize();
    assert(fixture.ui.controls[score.value.as.i64].text == "0");
    fixture.ui.userChanges(UiControlHandle(start.value.as.i64), UiControlChangeKind.activated, 0);
    assert(fixture.property("command").stringValue == "start");

    ScriptCallResult wrongDirection = invoke(functions, "ui_bind", score.value, domainId, entityId,
        textValue(Fixture.playerType), textValue("score"), textValue("edit"));
    assert(wrongDirection.message == "ui_bind: unsupportedDirection");

    assert(invoke(functions, "ui_unbind", shown.value).value.as.i64 == 1);
    assert(invoke(functions, "ui_destroy", menu.value).value.as.i64 == 1);
    assert(invoke(functions, "ui_destroy", menu.value).value.as.i64 == 0);
    ScriptCallResult gone = invoke(functions, "ui_set_text", menu.value, textValue("x"));
    assert(gone.message == "ui_set_text: ui: control not found");
}

unittest
{
    import bluelava.modules.ui.localization : UiCatalog, placeholders;
    import std.json : JSONValue;
    import std.algorithm : canFind;
    auto fixture = Fixture.create();
    scope (exit) fixture.destroy();
    auto provider = new InMemoryUiDefProvider();
    provider.catalog = `{"default":"en","bindings":{"menu.play":{"key":"start"}},
        "locales":{"en":{"messages":{"start":"Play {name}"}},
        "fr":{"messages":{"start":"Démarrer la partie avec {name}"}},
        "ja":{"messages":{"start":"開始 {name}"}},"ar":{"messages":{"start":"ابدأ {name}"}}}}`;
    assert(fixture.context.resources().add("game", provider));
    auto manager = new UiInterfaceManager(fixture.context, fixture.ui, fixture.bindings);
    scope (exit) manager.destroy();
    UiDefinition menu;
    menu.identifier = "menu";
    menu.root = UiControlDescription(UiControlKind.button, "play");
    menu.root.text = "Source";
    UiInterfaceHandle instance;
    UiFailure failure;
    UiInstantiateOptions options;
    options.instanceIdentifier = "test";
    assert(manager.instantiateDefinition(menu, "", options, instance, failure) == UiStatus.success);
    auto handle = manager.findControlInInterface(instance, "play");
    foreach (i, locale; ["en", "fr-CA", "ja", "ar", "de", "pseudo", "en"])
    {
        assert(manager.setLocale(locale));
        string text;
        assert(fixture.ui.text(handle, text) == UiStatus.success);
        assert(text.canFind(["Play", "Démarrer", "開始", "ابدأ", "Play", "⟦", "Play"][i]), text);
        assert(placeholders(text) == ["{name}"]);
        assert(handle == manager.findControlInInterface(instance, "play") && menu.root.text == "Source");
    }
    string origin;
    auto catalog = UiCatalog(provider.catalog);
    assert(catalog.resolve("fr-CA", "start", "", origin, ["name": JSONValue("Zoë")]) ==
        "Démarrer la partie avec Zoë" && origin == "fr");
}

// Which language applies, and what a change of language does to an open interface.
unittest
{
    import bluelava.core.configuration : registerRuntimeSettings, settingUiLanguage;
    import std.json : JSONValue;
    import std.process : environment;
    auto previous = environment.get("BLUE_LAVA_LOCALE");
    scope (exit)
    {
        if (previous is null) environment.remove("BLUE_LAVA_LOCALE");
        else environment["BLUE_LAVA_LOCALE"] = previous;
    }
    environment.remove("BLUE_LAVA_LOCALE");

    auto fixture = Fixture.create();
    scope (exit) fixture.destroy();
    registerRuntimeSettings(fixture.context.configuration());
    auto provider = new InMemoryUiDefProvider();
    provider.catalog = `{"default":"en","bindings":{"hud.score":{"key":"score"},"hud.rank":{"key":"rank"},
        "hud.pilot":{"key":"pilot"},"hud.quit":{"key":"quit"}},"locales":{
        "en":{"messages":{"score":"Score: {value, number}","rank":"Rank","pilot":"Pilot","quit":"Quit",
            "lives":{"one":"{count} life","other":"{count} lives"}}},
        "de":{"messages":{"score":"Punkte: {value, number}","rank":"Rang","pilot":"Pilotin","quit":"Beenden",
            "lives":{"one":"{count} Leben","other":"{count} Leben"}}},
        "fr":{"messages":{"score":"Score : {value, number}","rank":"Rang","pilot":"Pilote","quit":"Quitter"}}}}`;
    assert(fixture.context.resources().add("game", provider));
    auto manager = new UiInterfaceManager(fixture.context, fixture.ui, fixture.bindings);
    scope (exit) manager.destroy();

    void prefer(string language)
    {
        PropertyValue value;
        value.kind = PropertyValueKind.string;
        value.stringValue = language;
        assert(fixture.context.configuration().setUserPreference(settingUiLanguage, value).ok());
    }
    void score(string key, long points)
    {
        PropertyValue value;
        value.kind = PropertyValueKind.signedInteger;
        value.signedValue = points;
        fixture.bindings.setScriptValue(key, value);
    }

    UiDefinition hud;
    hud.identifier = "hud";
    hud.root = UiControlDescription(UiControlKind.column, "root");
    foreach (id; ["score", "rank", "pilot", "quit"])
    {
        auto child = UiControlDescription(id == "pilot" ? UiControlKind.textField :
            id == "quit" ? UiControlKind.button : UiControlKind.label, id);
        child.text = id == "pilot" ? "Pilot" : id;
        hud.root.children ~= child;
    }
    foreach (id; ["score", "rank"])
    {
        UiDefinitionBinding binding;
        binding.controlIdentifier = id;
        binding.targetKind = UiDefinitionBindingTargetKind.scriptValue;
        binding.settingIdentifier = id;
        binding.controlProperty = UiDefinitionBindingProperty.text;
        hud.bindings ~= binding;
        score(id, 1_234_567);
    }

    // The player's language wins over the operating system's.
    prefer("de_DE");
    UiInterfaceHandle open;
    UiFailure failure;
    assert(manager.instantiateDefinition(hud, "", UiInstantiateOptions.init, open, failure) == UiStatus.success);
    string shown(string id)
    {
        string text;
        assert(fixture.ui.text(manager.findControlInInterface(open, id), text) == UiStatus.success);
        return text;
    }
    fixture.bindings.synchronize();
    assert(manager.locale() == "de-DE");
    assert(shown("quit") == "Beenden" && shown("pilot") == "Pilotin");
    assert(shown("score") == "Punkte: 1.234.567", shown("score"));
    assert(shown("rank") == "1234567", "a message without {value} leaves a bound number alone");

    auto lives = fixture.ui.findControl("quit");
    assert(manager.setMessage(lives, "lives", ["count": JSONValue(2)]) == UiStatus.success);
    assert(shown("quit") == "2 Leben");
    assert(fixture.ui.setText(manager.findControlInInterface(open, "pilot"), "Zoë") == UiStatus.success);

    // Saving another language changes what is open, except what the player or a binding wrote.
    prefer("en");
    fixture.bindings.synchronize();
    assert(shown("quit") == "2 lives", shown("quit"));
    assert(shown("pilot") == "Zoë" && shown("rank") == "1234567");
    assert(shown("score") == "Score: 1,234,567", shown("score"));

    // A language for this run wins until it is cleared, and is not saved.
    assert(manager.setLocale("fr-CA"));
    fixture.bindings.synchronize();
    assert(manager.locale() == "fr-CA" && shown("score") == "Score : 1\u00a0234\u00a0567", shown("score"));
    assert(shown("quit") == "2 lives", "a missing French message falls back to English");
    PropertyValue saved;
    assert(fixture.context.configuration().get(settingUiLanguage, saved) && saved.stringValue == "en");
    assert(manager.setLocale(""));
    assert(manager.locale() == "en");

    assert(manager.localize("absent") == "[absent]");

    // The development override replaces the saved language of a game that starts.
    environment["BLUE_LAVA_LOCALE"] = "de";
    auto started = new UiInterfaceManager(fixture.context, fixture.ui);
    scope (exit) started.destroy();
    assert(started.locale() == "de");
    prefer("fr");
    assert(started.locale() == "fr");
    environment.remove("BLUE_LAVA_LOCALE");

    version (Posix)
    {
        // Without a saved language, the first language of the system that the game has.
        string[string] system;
        foreach (name; ["LC_ALL", "LC_MESSAGES", "LANG", "LANGUAGE"])
        {
            system[name] = environment.get(name);
            environment.remove(name);
        }
        scope (exit)
            foreach (name, value; system)
                if (value is null) environment.remove(name);
                else environment[name] = value;
        prefer("");
        assert(started.locale() == "en", "nothing says which language to use");
        environment["LANG"] = "nl_NL.UTF-8";
        environment["LANGUAGE"] = "nl:de_AT:fr";
        assert(started.setLocale("") && started.locale() == "de-AT");
        environment["LC_ALL"] = "fr_CA.UTF-8";
        environment.remove("LANGUAGE");
        assert(started.setLocale("") && started.locale() == "fr-CA");
    }
}

private final class InMemoryUiDefProvider : ResourceProvider, UiDefinitionProvider
{
    UiDefinition[string] defs;
    string catalog;

    bool exists(ResourceId id) { return (id.value in defs) !is null ||
        (id.value == "@asset:localization.json" && catalog.length); }
    ResourceMetadata metadata(ResourceId id) { return ResourceMetadata(id); }
    OwnedResource retrieve(ResourceId id)
    {
        OwnedResource result;
        result.identifier = id;
        if (id.value == "@asset:localization.json") result.bytes = cast(immutable(ubyte)[]) catalog;
        return result;
    }
    void release(ResourceId id) {}
    void destroy() { defs.clear(); }

    bool uiDefinitionExists(string id) { return (id in defs) !is null; }
    bool loadUiDefinition(string id, out UiDefinition def, out string error)
    {
        if (auto found = id in defs) { def = *found; return true; }
        error = "not found";
        return false;
    }
    bool listUiDefinitions(out string[] ids, out string error)
    {
        ids = defs.keys.dup;
        return true;
    }
}

unittest
{
    auto fixture = Fixture.create();
    scope (exit) fixture.destroy();
    auto provider = new InMemoryUiDefProvider();
    assert(fixture.context.resources().add("game", provider));
    auto manager = new UiInterfaceManager(fixture.context, fixture.ui, fixture.bindings);
    scope (exit) manager.destroy();

    UiDefinition menu;
    menu.identifier = "menu";
    menu.root = UiControlDescription(UiControlKind.column, "menu-root");
    menu.root.children = [UiControlDescription(UiControlKind.button, "help"),
        UiControlDescription(UiControlKind.button, "quit")];
    UiDefinitionAction show;
    show.controlIdentifier = "help";
    show.kind = UiActionKind.showScreen;
    show.screen = "game://@ui:rules";
    UiDefinitionAction quit;
    quit.controlIdentifier = "quit";
    quit.kind = UiActionKind.quit;
    menu.actions = [show, quit];
    provider.defs["menu"] = menu;
    UiDefinition rules;
    rules.identifier = "rules";
    rules.root = UiControlDescription(UiControlKind.button, "back");
    show.controlIdentifier = "back";
    show.screen = "game://@ui:menu";
    rules.actions = [show];
    provider.defs["rules"] = rules;

    UiFailure failure;
    UiDefinition invalid = rules;
    invalid.actions = rules.actions.dup;
    invalid.actions[0].screen = "game://@ui:rules";
    assert(validateUiDefinition(invalid, failure) == UiStatus.invalidDescription);
    invalid.actions[0].screen = "game://@ui:menu";
    invalid.actions[0].controlIdentifier = "not-a-button";
    assert(validateUiDefinition(invalid, failure) == UiStatus.invalidDescription);
    UiInterfaceHandle first;
    assert(manager.instantiateResource("game://@ui:menu", UiInstantiateOptions.init, first, failure)
        == UiStatus.success, failure.describe());
    auto root = manager.interfaceRoot(first);
    UiEvent event;
    event.control = manager.findControlInInterface(first, "help");
    event.kind = UiEventKind.pressed;
    fixture.ui.emitTyped(event);
    assert(manager.listInterfaces().length == 1);
    event.kind = UiEventKind.activated;
    foreach (source; [UiActivationSource.pointer, UiActivationSource.keyboard])
    {
        event.source = source;
        event.control = manager.findControlInInterface(first, "help");
        fixture.ui.emitTyped(event);
        auto back = fixture.ui.findControl("back");
        assert(manager.listInterfaces().length == 2 && back.isValid());
        assert(!fixture.ui.controls[root.value].visible && fixture.ui.controls[back.value].visible);
        event.control = back;
        fixture.ui.emitTyped(event);
        assert(fixture.ui.controls[root.value].visible && !fixture.ui.controls[back.value].visible);
    }
    assert(!fixture.context.session().exitRequested());
    event.control = manager.findControlInInterface(first, "quit");
    fixture.ui.emitTyped(event);
    assert(fixture.context.session().exitRequested());
}

// Complete Milestone 11 test: all control families, multi-instance UiInterfaceManager, deferred
// entity bindings, domain/config/user-preference/script bindings, UI-generated gameplay actions,
// modal results, collections/typeahead, pane decorations, domain destruction cleanup, and ScriptUiApi.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();

    // Activate headless Sulfur Input to verify UI-generated gameplay actions end-to-end!
    assert(fixture.context.modules().registerDescriptor(sulfurInputModuleDescriptor(fixture.context)) ==
        ModuleRegistrationStatus.success);
    assert(fixture.context.modules().activateCapabilities([inputCapability]) == ModuleActivationStatus.success);
    auto inputCap = cast(InputCapability) fixture.context.modules().capabilityProvider(inputCapability);
    assert(inputCap !is null);
    InputFailure inFail;
    assert(inputCap.registerContext(InputContextDefinition("game", "Game", "", 10, true, false, true, false), inFail) ==
        InputStatus.success);
    assert(inputCap.registerAction(InputActionDefinition("fire_weapon", "Fire", "", InputActionValueKind.digital, "game"), inFail) ==
        InputStatus.success);

    // Register a user-overridable configuration setting AND a non-user-overridable one
    ConfigurationSettingPolicy volPol;
    volPol.identifier = "audio.masterVolume";
    volPol.valueKind = PropertyValueKind.floatingPoint;
    volPol.defaultValue.kind = PropertyValueKind.floatingPoint;
    volPol.defaultValue.floatingValue = 0.75;
    volPol.hasMinimum = true; volPol.minimum = 0.0;
    volPol.hasMaximum = true; volPol.maximum = 1.0;
    volPol.overridableScopes = [ConfigurationScope.userPreferences];
    assert(fixture.context.configuration().registerEngineDefault(volPol) == ManifestStatus.success);

    ConfigurationSettingPolicy lockedPol;
    lockedPol.identifier = "server.tickRate";
    lockedPol.valueKind = PropertyValueKind.signedInteger;
    lockedPol.defaultValue.kind = PropertyValueKind.signedInteger;
    lockedPol.defaultValue.signedValue = 60;
    assert(fixture.context.configuration().registerEngineDefault(lockedPol) == ManifestStatus.success);

    // Build a comprehensive UiDefinition covering EVERY control family
    UiDefinition def;
    def.identifier = "hud";
    def.theme = "light";
    def.domainIdentifier = Fixture.domainIdentifier;
    def.selectionGroups = [
        UiSelectionGroupDescription("mode_group", UiSelectionPolicy.required, false),
        UiSelectionGroupDescription("tags_group", UiSelectionPolicy.optional, true),
    ];

    UiControlDescription root;
    root.kind = UiControlKind.column;
    root.identifier = "root";
    UiControlDescription lbl = UiControlDescription(UiControlKind.label, "status_lbl", "Ready");
    UiControlDescription fireBtn = UiControlDescription(UiControlKind.button, "fire_btn", "Fire");
    UiControlDescription cb3 = UiControlDescription(UiControlKind.checkbox, "tri_cb", "Mixed");
    cb3.threeState = true; cb3.value = 2;
    UiControlDescription radioA = UiControlDescription(UiControlKind.radioButton, "radio_a", "A");
    radioA.selectionGroup = "mode_group";
    UiControlDescription sw = UiControlDescription(UiControlKind.toggleSwitch, "mute_sw", "Mute");
    UiControlDescription sl = UiControlDescription(UiControlKind.slider, "vol_slider", "");
    sl.minimum = 0.0; sl.maximum = 1.0; sl.value = 0.75;
    UiControlDescription tf = UiControlDescription(UiControlKind.textField, "name_tf", "Hero");
    tf.textField.placeholder = "Enter name";
    UiControlDescription dd = UiControlDescription(UiControlKind.dropdown, "search_dd", "Find");
    dd.dropdownKind = UiDropdownKind.typeahead;
    dd.asyncItems = true;
    UiControlDescription modal = UiControlDescription(UiControlKind.modal, "confirm_dlg", "Quit?");
    modal.modal.variant = UiModalVariant.dialog;
    modal.modalActions = [UiModalActionDescription(1, "OK", true, false, true)];
    UiControlDescription col = UiControlDescription(UiControlKind.collection, "inv_tree", "");
    col.collection.tree = true;
    col.collection.multiple = true;
    col.collectionItems = [UiCollectionItem(1, 0, 10, "Weapons", "", "", 0, UiCollectionItemFlag.branch | UiCollectionItemFlag.lazyChildren)];
    UiControlDescription prog = UiControlDescription(UiControlKind.progress, "load_prog", "Loading");
    prog.progress.mode = UiProgressMode.determinate;
    prog.progress.minimum = 0; prog.progress.maximum = 100; prog.progress.value = 25;
    UiControlDescription tabs = UiControlDescription(UiControlKind.tabs, "main_tabs", "");
    tabs.children = [
        UiControlDescription(UiControlKind.pane, "tab_1", "Overview"),
        UiControlDescription(UiControlKind.pane, "tab_2", "Details"),
    ];
    UiControlDescription sp = UiControlDescription(UiControlKind.splitter, "main_split", "");
    sp.splitterFirst = "tab_1"; sp.splitterSecond = "tab_2";
    UiControlDescription sb = UiControlDescription(UiControlKind.scrollbar, "main_scroll", "");
    sb.scrollbarTarget = "tab_1";
    root.children = [lbl, fireBtn, cb3, radioA, sw, sl, tf, dd, modal, col, prog, tabs, sp, sb];
    def.root = root;

    // Declarative deferred entity binding (entity created AFTER UI!), userPref binding, and UI->Input action
    UiDefinitionBinding deferredBind;
    deferredBind.controlIdentifier = "status_lbl";
    deferredBind.entityName = "late_boss";
    deferredBind.componentType = Fixture.playerType;
    deferredBind.property = "score";
    deferredBind.direction = UiDefinitionBindingDirection.display;

    UiDefinitionBinding volBind;
    volBind.controlIdentifier = "vol_slider";
    volBind.targetKind = UiDefinitionBindingTargetKind.userPreference;
    volBind.settingIdentifier = "audio.masterVolume";
    volBind.direction = UiDefinitionBindingDirection.both;

    def.bindings = [deferredBind, volBind];
    def.actions = [UiDefinitionAction("fire_btn", UiEventKind.activated, "fire_weapon", 1.0, 0, false)];

    auto uiProv = new InMemoryUiDefProvider();
    uiProv.defs["hud"] = def;
    assert(fixture.context.resources().add("game", uiProv));

    auto manager = new UiInterfaceManager(fixture.context, fixture.ui, fixture.bindings);
    scope (exit) manager.destroy();

    // Instantiate the SAME definition TWICE -> independent instances with independent control state!
    UiInterfaceHandle inst1, inst2;
    UiFailure uiFail;
    assert(manager.instantiateResource("game://@ui:hud",
        UiInstantiateOptions("hud_1", Fixture.domainIdentifier), inst1, uiFail) == UiStatus.success, uiFail.describe());
    assert(manager.instantiateResource("game://@ui:hud",
        UiInstantiateOptions("hud_2", Fixture.domainIdentifier), inst2, uiFail) == UiStatus.success, uiFail.describe());
    assert(inst1 != inst2);
    auto lbl1 = manager.findControlInInterface(inst1, "status_lbl");
    auto lbl2 = manager.findControlInInterface(inst2, "status_lbl");
    assert(lbl1.isValid() && lbl2.isValid() && lbl1 != lbl2);
    assert(fixture.ui.activeTheme == UiTheme.light);

    // Late entity created AFTER UI -> deferred binding resolves automatically on synchronize!
    Entity lateBoss;
    EntityConfig bossCfg;
    bossCfg.name = "late_boss";
    assert(fixture.domain.entities().create(bossCfg, lateBoss) == EntityStatus.success);
    UiTestPlayer bossComp;
    bossComp.score = 999;
    assert(fixture.domain.components().attach(lateBoss.id(), bossComp) == ComponentStatus.success);
    fixture.bindings.synchronize();
    string lbl1Text, lbl2Text;
    assert(fixture.ui.text(lbl1, lbl1Text) == UiStatus.success && lbl1Text == "999");
    assert(fixture.ui.text(lbl2, lbl2Text) == UiStatus.success && lbl2Text == "999");

    // User preference binding writes back to ConfigurationManager; unauthorized setting is refused!
    auto volSlider1 = manager.findControlInInterface(inst1, "vol_slider");
    fixture.ui.userChanges(volSlider1, UiControlChangeKind.valueChanged, 0.35);
    PropertyValue volNow;
    assert(fixture.context.configuration().get("audio.masterVolume", volNow) && volNow.floatingValue == 0.35);

    auto stagedSlider = fixture.control(UiControlKind.slider, "staged_volume");
    UiBindingDescription staged;
    staged.control = stagedSlider;
    staged.target.targetKind = UiDefinitionBindingTargetKind.pendingPreference;
    staged.target.settingIdentifier = "audio.masterVolume";
    staged.direction = UiBindingDirection.both;
    UiBindingHandle stagedHandle;
    assert(fixture.bindings.bind(staged, stagedHandle) == UiBindingStatus.success);
    fixture.ui.userChanges(stagedSlider, UiControlChangeKind.valueChanged, 0.55);
    auto settings = fixture.context.configuration();
    assert(settings.hasPendingChanges());
    assert(settings.get("audio.masterVolume", volNow) && volNow.floatingValue == 0.35);
    assert(settings.applyPendingChanges().ok());
    assert(settings.get("audio.masterVolume", volNow) && volNow.floatingValue == 0.55);

    UiBindingDescription unauthBind;
    unauthBind.control = volSlider1;
    unauthBind.target.targetKind = UiDefinitionBindingTargetKind.userPreference;
    unauthBind.target.settingIdentifier = "server.tickRate";
    unauthBind.direction = UiBindingDirection.edit;
    UiBindingHandle ignoredHandle;
    assert(fixture.bindings.bind(unauthBind, ignoredHandle) == UiBindingStatus.unauthorizedOverride);

    // UI-generated gameplay action routes through InputCapability!
    auto fireBtn1 = manager.findControlInInterface(inst1, "fire_btn");
    UiEvent actEv;
    actEv.kind = UiEventKind.activated;
    actEv.control = fireBtn1;
    fixture.ui.emitTyped(actEv);
    InputActionState fireState;
    assert(inputCap.actionState("fire_weapon", fireState) && fireState.active);

    // Extended ScriptUiApi operations (dropdown supply, modal, collection, tabs, splitter, scroll, progress)
    auto scriptApi = new ScriptUiApi(fixture.context, fixture.ui, fixture.bindings, manager);
    auto fns = scriptApi.functions();
    auto dd1 = manager.findControlInInterface(inst1, "search_dd");
    auto dlg1 = manager.findControlInInterface(inst1, "confirm_dlg");
    auto col1 = manager.findControlInInterface(inst1, "inv_tree");
    auto prog1 = manager.findControlInInterface(inst1, "load_prog");
    assert(invoke(fns, "ui_modal_open", integerValue(cast(long) dlg1.value)).status == SULFUR_STATUS_SUCCESS);
    assert(invoke(fns, "ui_modal_is_open", integerValue(cast(long) dlg1.value)).value.as.i64 == 1);
    assert(invoke(fns, "ui_modal_close", integerValue(cast(long) dlg1.value), textValue("escape")).status == SULFUR_STATUS_SUCCESS);
    assert(invoke(fns, "ui_collection_insert", integerValue(cast(long) col1.value), integerValue(2),
        integerValue(1), textValue("Laser Rifle"), integerValue(0)).status == SULFUR_STATUS_SUCCESS);
    assert(invoke(fns, "ui_collection_filter", integerValue(cast(long) col1.value), textValue("laser")).status == SULFUR_STATUS_SUCCESS);
    assert(fixture.ui.collectionVisibleCount(col1) == 1);
    assert(invoke(fns, "ui_progress_configure", integerValue(cast(long) prog1.value),
        textValue("spinner"), textValue("active"), floatingValue(50.0)).status == SULFUR_STATUS_SUCCESS);
    assert(invoke(fns, "ui_dropdown_open", integerValue(cast(long) dd1.value)).status == SULFUR_STATUS_SUCCESS);
    assert(fixture.ui.isDropdownOpen(dd1));
    assert(invoke(fns, "ui_dropdown_is_open", integerValue(cast(long) dd1.value)).value.as.i64 == 1);
    assert(invoke(fns, "ui_dropdown_close", integerValue(cast(long) dd1.value)).status == SULFUR_STATUS_SUCCESS);
    assert(invoke(fns, "ui_dropdown_is_open", integerValue(cast(long) dd1.value)).value.as.i64 == 0);

    // Destroying the domain automatically cleans up all associated UI interfaces!
    assert(fixture.domain.destroy() == DomainStatus.success);
    assert(manager.listInterfaces().length == 0);
    assert(!fixture.ui.findControl("hud_1/status_lbl").isValid());
}

// Domain state, script values, collection models, multi-selection, and pane decorations.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();

    UiControlHandle countLabel = fixture.control(UiControlKind.label, "entity_count");
    UiControlHandle scriptField = fixture.control(UiControlKind.textField, "player_name");
    UiControlHandle invList = fixture.control(UiControlKind.collection, "script_inv");
    UiControlHandle tabsCtrl = fixture.control(UiControlKind.tabs, "main_tabs");
    UiControlHandle paneA = fixture.control(UiControlKind.pane, "tab_a");
    UiControlHandle paneB = fixture.control(UiControlKind.pane, "tab_b");
    UiControlHandle splitCtrl = fixture.control(UiControlKind.splitter, "main_split");
    UiControlHandle ddCtrl = fixture.control(UiControlKind.dropdown, "async_dd");

    // 1. Domain state binding
    UiBindingDescription domBind;
    domBind.control = countLabel;
    domBind.target.targetKind = UiDefinitionBindingTargetKind.domainState;
    domBind.target.domainIdentifier = Fixture.domainIdentifier;
    domBind.target.property = "entityCount";
    domBind.direction = UiBindingDirection.display;
    UiBindingHandle hDom;
    assert(fixture.bindings.bind(domBind, hDom) == UiBindingStatus.success);
    fixture.bindings.synchronize();
    string countText;
    assert(fixture.ui.text(countLabel, countText) == UiStatus.success && countText == "1");

    // 2. Script value bidirectional binding (with loop prevention)
    PropertyValue initialHero;
    initialHero.kind = PropertyValueKind.string;
    initialHero.stringValue = "Nova";
    fixture.bindings.setScriptValue("heroName", initialHero);
    UiBindingDescription scriptBind;
    scriptBind.control = scriptField;
    scriptBind.target.targetKind = UiDefinitionBindingTargetKind.scriptValue;
    scriptBind.target.property = "heroName";
    scriptBind.direction = UiBindingDirection.both;
    UiBindingHandle hScript;
    assert(fixture.bindings.bind(scriptBind, hScript) == UiBindingStatus.success);
    fixture.bindings.synchronize();
    string fieldText;
    assert(fixture.ui.text(scriptField, fieldText) == UiStatus.success && fieldText == "Nova");

    // User edits text field -> script value updates
    UiEvent textEv;
    textEv.kind = UiEventKind.textChanged;
    textEv.control = scriptField;
    textEv.text = "Orion";
    fixture.ui.emitTyped(textEv);
    PropertyValue scriptVal;
    assert(fixture.bindings.getScriptValue("heroName", scriptVal) && scriptVal.stringValue == "Orion");

    // 3. Script collection model binding
    UiCollectionItem it1;
    it1.id = 10;
    it1.text = "Medkit";
    UiCollectionItem it2;
    it2.id = 20;
    it2.text = "Keycard";
    fixture.bindings.setScriptCollection("backpack", [it1, it2]);
    UiBindingDescription colBind;
    colBind.control = invList;
    colBind.target.targetKind = UiDefinitionBindingTargetKind.scriptValue;
    colBind.target.property = "backpack";
    colBind.controlProperty = UiDefinitionBindingProperty.collectionItems;
    colBind.direction = UiBindingDirection.display;
    UiBindingHandle hCol;
    assert(fixture.bindings.bind(colBind, hCol) == UiBindingStatus.success);
    fixture.bindings.synchronize();
    assert(fixture.ui.collectionVisibleCount(invList) == 2);

    // 4. Tabs, splitter, pane scroll, and async dropdown supply
    UiTabItemConfig tabA;
    tabA.label = "Stats";
    UiTabItemConfig tabB;
    tabB.label = "Gear";
    assert(fixture.ui.insertTab(tabsCtrl, paneA, 0, tabA) == UiStatus.success);
    assert(fixture.ui.insertTab(tabsCtrl, paneB, 1, tabB) == UiStatus.success);
    assert(fixture.ui.selectTab(tabsCtrl, paneB) == UiStatus.success);
    assert(fixture.ui.selectedTab(tabsCtrl) == paneB);
    assert(fixture.ui.resizeSplitter(splitCtrl, 320.0) == UiStatus.success);
    assert(fixture.ui.collapseSplitter(splitCtrl, true) == UiStatus.success);
    assert(fixture.ui.restoreSplitter(splitCtrl) == UiStatus.success);
    assert(fixture.ui.setPaneScroll(paneA, 12.0, 48.0) == UiStatus.success);
    double sx, sy, smx, smy;
    assert(fixture.ui.getPaneScroll(paneA, sx, sy, smx, smy) == UiStatus.success && sx == 12.0 && sy == 48.0);

    UiDropdownItem asyncItem;
    asyncItem.id = 77;
    asyncItem.label = "Remote Match";
    assert(fixture.ui.supplyDropdownItems(ddCtrl, 1, [asyncItem]) == UiStatus.success);
    assert(fixture.ui.selectDropdownItem(ddCtrl, 77) == UiStatus.success);
    UiDropdownChoice choice;
    assert(fixture.ui.dropdownSelection(ddCtrl, choice) == UiStatus.success && choice.itemId == 77);
}

// Live pointer reload (`reloadDefinitionPointer`) and rollback safety when reload fails.
unittest
{
    static final class MutableUiProvider : ResourceProvider, UiDefinitionProvider
    {
        UiDefinition[string] defs;
        bool failLoad = false;

        bool exists(ResourceId id) { return (id.value in defs) !is null; }
        ResourceMetadata metadata(ResourceId id) { return ResourceMetadata(id); }
        OwnedResource retrieve(ResourceId id) { return OwnedResource(id); }
        void release(ResourceId id) {}
        void destroy() {}

        bool uiDefinitionExists(string id) { return (id in defs) !is null; }
        bool loadUiDefinition(string id, out UiDefinition definition, out string error)
        {
            if (failLoad)
            {
                error = "simulated reload failure";
                return false;
            }
            if (auto found = id in defs)
            {
                definition = *found;
                return true;
            }
            error = "not found";
            return false;
        }
        bool listUiDefinitions(out string[] identifiers, out string error)
        {
            identifiers = defs.keys.dup;
            return true;
        }
    }

    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();

    auto provider = new MutableUiProvider();
    UiDefinition v1;
    v1.identifier = "hud";
    v1.root.kind = UiControlKind.column;
    v1.root.identifier = "root";
    UiControlDescription lbl1;
    lbl1.kind = UiControlKind.label;
    lbl1.identifier = "status";
    lbl1.text = "v1";
    v1.root.children = [lbl1];
    provider.defs["hud"] = v1;

    assert(fixture.context.resources().add("game", provider));
    auto manager = new UiInterfaceManager(fixture.context, fixture.ui, fixture.bindings);
    scope (exit) manager.destroy();

    UiInstantiateOptions opts;
    opts.instanceIdentifier = "main_hud";
    UiInterfaceHandle handle;
    UiFailure failure;
    assert(manager.instantiateResource("game://@ui:hud", opts, handle, failure) == UiStatus.success,
        failure.describe());
    string txt;
    assert(fixture.ui.text(manager.findControlInInterface(handle, "status"), txt) == UiStatus.success &&
        txt == "v1");

    // Failed reload must preserve existing live UI controls!
    provider.failLoad = true;
    size_t reloadedCount;
    assert(manager.reloadDefinitionPointer("@ui:hud", reloadedCount, failure) != UiStatus.success);
    assert(reloadedCount == 0);
    assert(fixture.ui.text(manager.findControlInInterface(handle, "status"), txt) == UiStatus.success &&
        txt == "v1");

    // Successful reload updates live UI controls while keeping the interface handle stable!
    provider.failLoad = false;
    UiDefinition v2 = v1;
    v2.root.children = [lbl1];
    v2.root.children[0].text = "v2";
    provider.defs["hud"] = v2;
    assert(manager.reloadDefinitionPointer("@ui:hud", reloadedCount, failure) == UiStatus.success,
        failure.describe());
    assert(reloadedCount == 1);
    assert(manager.findInterface("main_hud") == handle);
    assert(fixture.ui.text(manager.findControlInInterface(handle, "status"), txt) == UiStatus.success &&
        txt == "v2");
}

// A definition's scaling reaches the provider, and indicator and slider geometry survive instantiation.
unittest
{
    static final class ScalingUi : FakeUi, UiScaleAccess
    {
        UiScaling applied;
        UiControlDescription[string] created;

        override UiStatus createControl(UiControlHandle parent, const UiControlDescription description,
            out UiControlHandle control, out UiFailure failure)
        {
            created[description.identifier] = cast(UiControlDescription) description;
            return super.createControl(parent, description, control, failure);
        }

        UiStatus setUiScale(double scale) { return UiStatus.success; }
        double uiScale() { return 1.0; }
        UiStatus setTextScale(double scale) { return UiStatus.success; }
        double textScale() { return 1.0; }
        UiStatus setLayoutScaling(const UiScaling scaling)
        {
            applied = scaling;
            return UiStatus.success;
        }
        UiScaling layoutScaling() { return applied; }
    }

    static final class DefinitionProvider : ResourceProvider, UiDefinitionProvider
    {
        UiDefinition[string] defs;

        bool exists(ResourceId id) { return (id.value in defs) !is null; }
        ResourceMetadata metadata(ResourceId id) { return ResourceMetadata(id); }
        OwnedResource retrieve(ResourceId id) { return OwnedResource(id); }
        void release(ResourceId id) {}
        void destroy() {}

        bool uiDefinitionExists(string id) { return (id in defs) !is null; }
        bool loadUiDefinition(string id, out UiDefinition definition, out string error)
        {
            if (auto found = id in defs)
            {
                definition = *found;
                return true;
            }
            error = "not found";
            return false;
        }
        bool listUiDefinitions(out string[] identifiers, out string error)
        {
            identifiers = defs.keys.dup;
            return true;
        }
    }

    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    auto scaled = new ScalingUi();
    fixture.bindings.destroy();
    fixture.ui = scaled;
    fixture.bindings = new UiBindings(fixture.context, scaled);

    UiDefinition definition;
    definition.identifier = "menu";
    definition.scaling = UiScaling(true, 1280, 720, UiScaleMode.height);
    definition.root.kind = UiControlKind.column;
    definition.root.identifier = "root";
    UiControlDescription toggle;
    toggle.kind = UiControlKind.checkbox;
    toggle.identifier = "fullscreen";
    toggle.hasIndicatorGeometry = true;
    toggle.indicatorGeometry.width = 32;
    toggle.indicatorGeometry.height = 32;
    UiControlDescription volume;
    volume.kind = UiControlKind.slider;
    volume.identifier = "volume";
    volume.maximum = 100;
    volume.hasSliderGeometry = true;
    volume.sliderGeometry = UiSliderGeometry(32, 30, 28);
    definition.root.children = [toggle, volume];

    UiDefinition invalid = definition;
    invalid.scaling.referenceHeight = 0;
    UiFailure failure;
    assert(validateUiDefinition(invalid, failure) != UiStatus.success);
    assert(validateUiDefinition(definition, failure) == UiStatus.success, failure.describe());

    auto provider = new DefinitionProvider();
    provider.defs["menu"] = definition;
    assert(fixture.context.resources().add("game", provider));
    auto manager = new UiInterfaceManager(fixture.context, scaled, fixture.bindings);
    scope (exit) manager.destroy();

    UiInstantiateOptions options;
    options.instanceIdentifier = "main_menu";
    UiInterfaceHandle handle;
    assert(manager.instantiateResource("game://@ui:menu", options, handle, failure) == UiStatus.success,
        failure.describe());
    assert(scaled.applied.enabled && scaled.applied.mode == UiScaleMode.height &&
        scaled.applied.referenceWidth == 1280 && scaled.applied.referenceHeight == 720);
    import std.algorithm.searching : endsWith;
    const(UiControlDescription)* checkbox, slider;
    foreach (identifier, ref description; scaled.created)
    {
        if (identifier.endsWith("fullscreen"))
            checkbox = &description;
        if (identifier.endsWith("volume"))
            slider = &description;
    }
    assert(checkbox !is null && checkbox.hasIndicatorGeometry && checkbox.indicatorGeometry.width == 32);
    assert(slider !is null && slider.hasSliderGeometry && slider.sliderGeometry.trackThickness == 32 &&
        slider.sliderGeometry.handleWidth == 30 && slider.sliderGeometry.handleHeight == 28);
}

unittest
{
    import bluelava.core.manifest : ConfigurationSettingPolicy, ConfigurationScope;
    import bluelava.core.session : SessionConfig, SessionState;

    final class MotionFakeUi : FakeUi, UiControlMotion
    {
        UiMotionCommand[] commands;
        UiControlHandle[] commandControls;

        UiStatus controlMotion(UiControlHandle control, UiMotionCommand command)
        {
            commands ~= command;
            commandControls ~= control;
            return UiStatus.success;
        }
    }

    auto fixture = Fixture.create();
    scope (exit) fixture.destroy();
    auto motionUi = new MotionFakeUi();
    fixture.bindings.destroy();
    fixture.bindings = new UiBindings(fixture.context, motionUi);

    // Configure menu and gameplay domains for title -> start scene -> pause overlay -> resume/quit with zero scripts.
    import bluelava.core.domain_types : DomainConfig;
    import bluelava.core.manifest : ManifestStatus;
    import bluelava.core.session : SessionStatus;
    DomainConfig menuDomain;
    menuDomain.identifier = "menu";
    menuDomain.name = "Menu";
    menuDomain.description = "Menu domain";
    DomainConfig worldDomain;
    worldDomain.identifier = "world";
    worldDomain.name = "World";
    worldDomain.description = "World domain";
    SessionConfig sessionCfg;
    sessionCfg.domains = [menuDomain, worldDomain];
    sessionCfg.policy.menuDomains = ["menu"];
    sessionCfg.policy.gameplayDomains = ["world"];
    sessionCfg.policy.startInMainMenu = true;
    string cfgError;
    fixture.context.persistence().setLocalAuthority(true);
    assert(fixture.context.session().configure(sessionCfg, cfgError) == SessionStatus.success, cfgError);
    auto entered = fixture.context.session().enterMainMenu();
    assert(entered.ok(), entered.error);

    ConfigurationSettingPolicy mutePolicy;
    mutePolicy.identifier = "audio.muted";
    mutePolicy.displayName = "Muted";
    mutePolicy.valueKind = PropertyValueKind.boolean;
    mutePolicy.defaultValue = PropertyValue(PropertyValueKind.boolean, false);
    mutePolicy.overridableScopes = [ConfigurationScope.runtimeState, ConfigurationScope.userPreferences];
    assert(fixture.context.configuration().registerEngineDefault(mutePolicy) == ManifestStatus.success);

    auto provider = new InMemoryUiDefProvider();
    assert(fixture.context.resources().add("game", provider));
    auto manager = new UiInterfaceManager(fixture.context, motionUi, fixture.bindings);
    scope (exit) manager.destroy();

    UiControlDescription panel = UiControlDescription(UiControlKind.column, "panel");
    panel.visible = false;
    UiControlDescription badge = UiControlDescription(UiControlKind.label, "badge");
    badge.motion = UiMotion(true, 0, 0, 100, 0, 1.0, UiMotionRepeat.once);

    UiDefinition titleDef;
    titleDef.identifier = "title";
    titleDef.root = UiControlDescription(UiControlKind.column, "title-root");
    titleDef.root.children = [
        UiControlDescription(UiControlKind.button, "start"),
        UiControlDescription(UiControlKind.button, "open-settings"),
        UiControlDescription(UiControlKind.button, "open-pause"),
        UiControlDescription(UiControlKind.button, "show-panel"),
        UiControlDescription(UiControlKind.button, "hide-panel"),
        UiControlDescription(UiControlKind.button, "toggle-panel"),
        UiControlDescription(UiControlKind.button, "disable-start"),
        UiControlDescription(UiControlKind.button, "enable-start"),
        UiControlDescription(UiControlKind.button, "play-anim"),
        UiControlDescription(UiControlKind.button, "stop-anim"),
        UiControlDescription(UiControlKind.button, "reset-anim"),
        UiControlDescription(UiControlKind.button, "set-flag"),
        UiControlDescription(UiControlKind.button, "toggle-flag"),
        UiControlDescription(UiControlKind.button, "reset-flag"),
        UiControlDescription(UiControlKind.button, "toggle-mute"),
        UiControlDescription(UiControlKind.button, "reset-mute"),
        UiControlDescription(UiControlKind.button, "play-sfx"),
        panel,
        badge,
    ];
    UiDefinitionAction makeAction(string ctrl, UiActionKind kind, string screen = null, string target = null,
        string value = null)
    {
        UiDefinitionAction a;
        a.controlIdentifier = ctrl;
        a.kind = kind;
        a.screen = screen;
        a.target = target;
        a.value = value;
        return a;
    }
    titleDef.actions = [
        makeAction("start", UiActionKind.loadScene, null, "world"),
        makeAction("open-settings", UiActionKind.showScreen, "game://@ui:settings"),
        makeAction("open-pause", UiActionKind.pushOverlay, "game://@ui:pause"),
        makeAction("show-panel", UiActionKind.showControl, null, "panel"),
        makeAction("hide-panel", UiActionKind.hideControl, null, "panel"),
        makeAction("toggle-panel", UiActionKind.toggleControl, null, "panel"),
        makeAction("disable-start", UiActionKind.disableControl, null, "start"),
        makeAction("enable-start", UiActionKind.enableControl, null, "start"),
        makeAction("play-anim", UiActionKind.resetAnimation, null, "badge"),
        makeAction("play-anim", UiActionKind.playAnimation, null, "badge"),
        makeAction("stop-anim", UiActionKind.stopAnimation, null, "badge"),
        makeAction("reset-anim", UiActionKind.resetAnimation, null, "badge"),
        makeAction("set-flag", UiActionKind.setState, null, "state:ready", "true"),
        makeAction("toggle-flag", UiActionKind.toggleState, null, "state:ready"),
        makeAction("reset-flag", UiActionKind.resetState, null, "state:ready"),
        makeAction("toggle-mute", UiActionKind.toggleState, null, "setting:audio.muted"),
        makeAction("reset-mute", UiActionKind.resetState, null, "setting:audio.muted"),
        makeAction("play-sfx", UiActionKind.playSound, null, "content://@audio:click.wav"),
    ];
    provider.defs["title"] = titleDef;

    UiDefinition settingsDef;
    settingsDef.identifier = "settings";
    settingsDef.root = UiControlDescription(UiControlKind.button, "settings-back");
    settingsDef.actions = [makeAction("settings-back", UiActionKind.back)];
    provider.defs["settings"] = settingsDef;

    UiDefinition pauseDef;
    pauseDef.identifier = "pause";
    pauseDef.root = UiControlDescription(UiControlKind.column, "pause-root");
    pauseDef.root.children = [
        UiControlDescription(UiControlKind.button, "resume"),
        UiControlDescription(UiControlKind.button, "quit-btn"),
    ];
    pauseDef.actions = [
        makeAction("resume", UiActionKind.popOverlay),
        makeAction("quit-btn", UiActionKind.quit),
    ];
    provider.defs["pause"] = pauseDef;

    // Validation catches missing controls, non-animated targets, bad audio refs, and empty targets.
    UiFailure failure;
    assert(validateUiDefinition(titleDef, failure) == UiStatus.success, failure.describe());
    UiDefinition bad = titleDef;
    bad.actions = [makeAction("show-panel", UiActionKind.showControl, null, "missing")];
    assert(validateUiDefinition(bad, failure) == UiStatus.invalidDescription);
    bad.actions = [makeAction("play-anim", UiActionKind.playAnimation, null, "panel")];
    assert(validateUiDefinition(bad, failure) == UiStatus.invalidDescription);
    bad.actions = [makeAction("play-sfx", UiActionKind.playSound, null, "not-audio.wav")];
    assert(validateUiDefinition(bad, failure) == UiStatus.invalidDescription);
    bad.actions = [makeAction("start", UiActionKind.loadScene, null, "")];
    assert(validateUiDefinition(bad, failure) == UiStatus.invalidDescription);
    bad.actions = [makeAction("set-flag", UiActionKind.setState, null, "")];
    assert(validateUiDefinition(bad, failure) == UiStatus.invalidDescription);

    UiInterfaceHandle title;
    assert(manager.instantiateResource("game://@ui:title", UiInstantiateOptions.init, title, failure) ==
        UiStatus.success, failure.describe());

    void activate(UiInterfaceHandle iface, string localId, UiActivationSource source)
    {
        UiEvent ev;
        ev.control = manager.findControlInInterface(iface, localId);
        assert(ev.control.isValid(), localId);
        ev.kind = UiEventKind.activated;
        ev.source = source;
        motionUi.emitTyped(ev);
    }

    // Exercise every declarative flow action from both mouse click and keyboard activation.
    foreach (source; [UiActivationSource.pointer, UiActivationSource.keyboard])
    {
        // Control visibility
        auto panelHandle = manager.findControlInInterface(title, "panel");
        activate(title, "show-panel", source);
        assert(motionUi.controls[panelHandle.value].visible);
        activate(title, "hide-panel", source);
        assert(!motionUi.controls[panelHandle.value].visible);
        activate(title, "toggle-panel", source);
        assert(motionUi.controls[panelHandle.value].visible);
        activate(title, "toggle-panel", source);
        assert(!motionUi.controls[panelHandle.value].visible);

        // Enable / disable
        auto startHandle = manager.findControlInInterface(title, "start");
        activate(title, "disable-start", source);
        assert(!motionUi.controls[startHandle.value].enabled);
        activate(title, "enable-start", source);
        assert(motionUi.controls[startHandle.value].enabled);

        // Animation commands
        motionUi.commands = null;
        activate(title, "play-anim", source);
        assert(motionUi.commands == [UiMotionCommand.reset, UiMotionCommand.play]);
        activate(title, "stop-anim", source);
        activate(title, "reset-anim", source);
        assert(motionUi.commands == [UiMotionCommand.reset, UiMotionCommand.play,
            UiMotionCommand.stop, UiMotionCommand.reset]);

        // State & setting actions
        PropertyValue val;
        activate(title, "set-flag", source);
        assert(fixture.bindings.getScriptValue("ready", val) && val.booleanValue);
        activate(title, "toggle-flag", source);
        assert(fixture.bindings.getScriptValue("ready", val) && !val.booleanValue);
        activate(title, "set-flag", source);
        activate(title, "reset-flag", source);
        assert(fixture.bindings.getScriptValue("ready", val) && !val.booleanValue);

        activate(title, "toggle-mute", source);
        assert(fixture.context.configuration().get("audio.muted", val) && val.booleanValue);
        activate(title, "reset-mute", source);
        assert(fixture.context.configuration().get("audio.muted", val) && !val.booleanValue);

        // Optional audio cleanly no-ops when audio capability is inactive
        activate(title, "play-sfx", source);

        // Screen navigation + Back
        activate(title, "open-settings", source);
        auto settingsBack = motionUi.findControl("settings-back");
        assert(settingsBack.isValid() && !motionUi.controls[manager.interfaceRoot(title).value].visible);
        UiEvent backEv;
        backEv.control = settingsBack;
        backEv.kind = UiEventKind.activated;
        backEv.source = source;
        motionUi.emitTyped(backEv);
        assert(motionUi.controls[manager.interfaceRoot(title).value].visible);

        // Push overlay keeps underlying screen visible; Pop overlay hides it
        activate(title, "open-pause", source);
        auto resume = motionUi.findControl("resume");
        assert(resume.isValid() && motionUi.controls[manager.interfaceRoot(title).value].visible);
        auto pauseRoot = motionUi.findControl("pause-root");
        assert(motionUi.controls[pauseRoot.value].visible);
        UiEvent resumeEv;
        resumeEv.control = resume;
        resumeEv.kind = UiEventKind.activated;
        resumeEv.source = source;
        motionUi.emitTyped(resumeEv);
        assert(!motionUi.controls[pauseRoot.value].visible);
        assert(motionUi.controls[manager.interfaceRoot(title).value].visible);
    }

    // End-to-end flow: Title screen -> loadScene("world") -> pushOverlay(pause) -> quit (zero scripts)
    activate(title, "start", UiActivationSource.pointer);
    assert(fixture.context.session().state() == SessionState.active);
    activate(title, "open-pause", UiActivationSource.keyboard);
    assert(motionUi.controls[motionUi.findControl("pause-root").value].visible);
    UiEvent quitEv;
    quitEv.control = motionUi.findControl("quit-btn");
    quitEv.kind = UiEventKind.activated;
    quitEv.source = UiActivationSource.keyboard;
    motionUi.emitTyped(quitEv);
    assert(fixture.context.session().exitRequested());
}

// Screen ambient sounds: interval math, validation, visibility gating, non-overlap, exit stop, and revisit restart.
unittest
{
    import bluelava.core.entity_model : EntityReference;
    import bluelava.core.module_descriptors : EngineModule, ModuleDescriptor,
        ModuleExecutionEnvironment, ModuleRegistrationStatus, ModuleVersion;
    import bluelava.core.module_registry : ModuleActivationStatus;
    import bluelava.modules.audio.api : AudioCapability, AudioListenerComponent, AudioStatus,
        PlaybackState, SoundHandle, SoundSourceComponent, SoundState, audioCapability;
    import bluelava.modules.scene.api : SceneInstanceHandle, SceneNode;
    import bluelava.sulfur.native : SULFUR_STATUS_SUCCESS, sulfur_event_loop_wait_timeout;
    import core.time : MonoTime, msecs;

    // Interval conversion helper
    assert(ambientDelayNanoseconds(5.0, 15.0, 0.0) == 5_000_000_000UL);
    assert(ambientDelayNanoseconds(5.0, 15.0, 0.5) == 10_000_000_000UL);
    assert(ambientDelayNanoseconds(5.0, 15.0, 1.0) == 15_000_000_000UL);
    assert(ambientDelayNanoseconds(0.02, 0.02, 0.7) == 20_000_000UL);
    assert(ambientDelayNanoseconds(0.0, 0.05, 0.0) == 1UL);
    assert(ambientDelayNanoseconds(2.0, 4.0, double.nan) == 2_000_000_000UL);

    final class FakeAudio : EngineModule, AudioCapability
    {
        ulong nextHandle = 1;
        PlaybackState[ulong] states;
        string[] createdResources;
        ulong[] played;
        ulong[] stopped;
        ulong[] destroyed;
        bool keepPlaying;

        AudioStatus playUiSound(string resource) { return AudioStatus.success; }
        AudioStatus createUiSound(string resource, out SoundHandle sound)
        {
            sound = SoundHandle(nextHandle++);
            states[sound.value] = PlaybackState.stopped;
            createdResources ~= resource;
            return AudioStatus.success;
        }
        bool uiSoundPending() { return false; }
        AudioStatus createSound(string, SoundSourceComponent, out SoundHandle) { return AudioStatus.unavailable; }
        AudioStatus destroySound(SoundHandle sound)
        {
            if ((sound.value in states) is null) return AudioStatus.notFound;
            states.remove(sound.value);
            destroyed ~= sound.value;
            return AudioStatus.success;
        }
        AudioStatus soundFor(EntityReference, out SoundHandle) { return AudioStatus.notFound; }
        AudioStatus play(SoundHandle sound)
        {
            if ((sound.value in states) is null) return AudioStatus.notFound;
            states[sound.value] = keepPlaying ? PlaybackState.playing : PlaybackState.stopped;
            played ~= sound.value;
            return AudioStatus.success;
        }
        AudioStatus pause(SoundHandle) { return AudioStatus.unavailable; }
        AudioStatus resume(SoundHandle) { return AudioStatus.unavailable; }
        AudioStatus stop(SoundHandle sound)
        {
            if ((sound.value in states) is null) return AudioStatus.notFound;
            states[sound.value] = PlaybackState.stopped;
            stopped ~= sound.value;
            return AudioStatus.success;
        }
        AudioStatus seek(SoundHandle, ulong) { return AudioStatus.unavailable; }
        AudioStatus setLooping(SoundHandle, bool) { return AudioStatus.unavailable; }
        AudioStatus setGain(SoundHandle, float) { return AudioStatus.unavailable; }
        AudioStatus setPitch(SoundHandle, float) { return AudioStatus.unavailable; }
        AudioStatus pitch(SoundHandle, out float) { return AudioStatus.unavailable; }
        AudioStatus setPlaybackRate(SoundHandle, float) { return AudioStatus.unavailable; }
        AudioStatus state(SoundHandle sound, out SoundState outState)
        {
            auto found = sound.value in states;
            if (found is null) return AudioStatus.notFound;
            outState = SoundState.init;
            outState.state = *found;
            outState.ended = *found == PlaybackState.stopped;
            return AudioStatus.success;
        }
        AudioStatus setGroupGain(string, string, float) { return AudioStatus.unavailable; }
        AudioStatus groupGain(string, string, out float) { return AudioStatus.unavailable; }
        AudioStatus setGlobalGroupGain(string, float) { return AudioStatus.unavailable; }
        AudioStatus setMasterGain(float) { return AudioStatus.unavailable; }
        AudioStatus masterGain(out float) { return AudioStatus.unavailable; }
        AudioStatus setMasterMuted(bool) { return AudioStatus.unavailable; }
        bool isMasterMuted() { return false; }
        AudioStatus setGroup(SoundHandle, string) { return AudioStatus.unavailable; }
        AudioStatus setListener(string, AudioListenerComponent) { return AudioStatus.unavailable; }
        AudioStatus setListenerEntity(EntityReference) { return AudioStatus.unavailable; }
        AudioStatus setSceneListener(string, SceneInstanceHandle, SceneNode, bool) { return AudioStatus.unavailable; }
        AudioStatus render(string, size_t, out float[]) { return AudioStatus.unavailable; }
    }

    auto fixture = Fixture.create();
    scope (exit) fixture.destroy();

    auto fakeAudio = new FakeAudio();
    ModuleDescriptor audioDesc;
    audioDesc.identifier = "test.fake-audio";
    audioDesc.displayName = "Fake Audio";
    audioDesc.description = "Fake audio capability for unit tests";
    audioDesc.semanticVersion = ModuleVersion(1, 0, 0);
    audioDesc.providedCapabilities = [audioCapability];
    audioDesc.executionEnvironments = [ModuleExecutionEnvironment.sharedEnvironment];
    audioDesc.instanceFactory = () => fakeAudio;
    assert(fixture.context.modules().registerDescriptor(audioDesc) == ModuleRegistrationStatus.success);
    assert(fixture.context.modules().activateCapabilities([audioCapability]) == ModuleActivationStatus.success);

    auto provider = new InMemoryUiDefProvider();
    assert(fixture.context.resources().add("game", provider));
    auto manager = new UiInterfaceManager(fixture.context, fixture.ui, fixture.bindings);
    scope (exit) manager.destroy();

    UiDefinition menuDef;
    menuDef.identifier = "menu";
    menuDef.root = UiControlDescription(UiControlKind.column, "menu-root");
    menuDef.root.children = [UiControlDescription(UiControlKind.button, "open-settings")];
    UiDefinitionAction toSettings;
    toSettings.controlIdentifier = "open-settings";
    toSettings.kind = UiActionKind.showScreen;
    toSettings.screen = "game://@ui:settings";
    menuDef.actions = [toSettings];
    menuDef.ambientSounds = [UiAmbientSound("content://@audio:whale-call.wav", 0.015, 0.025)];
    provider.defs["menu"] = menuDef;

    UiDefinition settingsDef;
    settingsDef.identifier = "settings";
    settingsDef.root = UiControlDescription(UiControlKind.button, "back-btn");
    UiDefinitionAction goBack;
    goBack.controlIdentifier = "back-btn";
    goBack.kind = UiActionKind.back;
    settingsDef.actions = [goBack];
    provider.defs["settings"] = settingsDef;

    // Validation catches bad resources, negative min, inverted ranges, zero max, and non-finite values.
    UiFailure failure;
    assert(validateUiDefinition(menuDef, failure) == UiStatus.success, failure.describe());
    foreach (badSound; [
        UiAmbientSound("whale-call.wav", 1, 2),
        UiAmbientSound("content://@audio:../secret.wav", 1, 2),
        UiAmbientSound("content://@audio:whale.wav", -1, 2),
        UiAmbientSound("content://@audio:whale.wav", 5, 2),
        UiAmbientSound("content://@audio:whale.wav", 0, 0),
        UiAmbientSound("content://@audio:whale.wav", double.nan, 2),
    ])
    {
        UiDefinition bad = menuDef;
        bad.ambientSounds = [badSound];
        assert(validateUiDefinition(bad, failure) == UiStatus.invalidDescription);
    }

    void waitForLoop(long ms)
    {
        auto deadline = MonoTime.currTime + msecs(ms);
        while (MonoTime.currTime < deadline)
        {
            auto st = sulfur_event_loop_wait_timeout(fixture.context.eventLoop(), 5_000_000UL);
            assert(st == SULFUR_STATUS_SUCCESS);
        }
    }

    // Hidden screen must never schedule or play ambient sounds.
    UiInstantiateOptions hiddenOpts;
    hiddenOpts.visible = false;
    UiInterfaceHandle menu;
    assert(manager.instantiateResource("game://@ui:menu", hiddenOpts, menu, failure) == UiStatus.success,
        failure.describe());
    waitForLoop(60);
    assert(fakeAudio.played.length == 0);

    // Showing the screen starts scheduling and avoids overlapping while the previous call is playing.
    fakeAudio.keepPlaying = true;
    assert(manager.setInterfaceVisible(menu, true) == UiStatus.success);
    waitForLoop(100);
    assert(fakeAudio.played.length == 1);
    assert(fakeAudio.createdResources[0] == "content://@audio:whale-call.wav");
    assert(fakeAudio.states.length == 1);

    // Once the active call finishes, the next timer fire releases it and plays a new call.
    ulong firstSound = fakeAudio.played[0];
    fakeAudio.states[firstSound] = PlaybackState.stopped;
    waitForLoop(60);
    assert(fakeAudio.played.length == 2);
    assert(fakeAudio.destroyed.length == 1 && fakeAudio.destroyed[0] == firstSound);

    // Exiting via declarative showScreen stops and destroys the active call and halts future plays.
    UiEvent navEv;
    navEv.control = manager.findControlInInterface(menu, "open-settings");
    navEv.kind = UiEventKind.activated;
    navEv.source = UiActivationSource.pointer;
    fixture.ui.emitTyped(navEv);
    assert(fakeAudio.stopped.length == 1 && fakeAudio.stopped[0] == fakeAudio.played[1]);
    assert(fakeAudio.states.length == 0);
    size_t playedBeforeWait = fakeAudio.played.length;
    waitForLoop(70);
    assert(fakeAudio.played.length == playedBeforeWait);

    // Revisiting via back restarts ambient sound scheduling cleanly (repeated visits).
    UiEvent backEv;
    backEv.control = fixture.ui.findControl("back-btn");
    backEv.kind = UiEventKind.activated;
    backEv.source = UiActivationSource.keyboard;
    fixture.ui.emitTyped(backEv);
    waitForLoop(60);
    assert(fakeAudio.played.length == playedBeforeWait + 1);

    // Destroy stops and releases the active sound cleanly.
    ulong activeOnExit = fakeAudio.played[$ - 1];
    assert(manager.destroyInterface(menu));
    assert(fakeAudio.states.length == 0);
    assert(fakeAudio.stopped[$ - 1] == activeOnExit);
}

// Common UI Flow actions: New Game, Pause/Resume/Toggle Pause, Return to Menu (resetting gameplay
// state on restart), Quit, and Apply/Discard/Reset options with zero scripts.
unittest
{
    import bluelava.core.configuration : ConfigurationScope, settingAudioMasterMuted,
        settingWindowFullscreen;
    import bluelava.core.domain : Domain;
    import bluelava.core.domain_types : DomainConfig;
    import bluelava.core.manifest : ManifestStatus;
    import bluelava.core.session : SessionStatus;

    auto fixture = Fixture.create();
    scope (exit) fixture.destroy();

    DomainConfig menuDomain;
    menuDomain.identifier = "menu";
    menuDomain.name = "Menu";
    menuDomain.description = "Menu domain";
    DomainConfig worldDomain;
    worldDomain.identifier = "world";
    worldDomain.name = "World";
    worldDomain.description = "World domain";
    SessionConfig sessionCfg;
    sessionCfg.domains = [menuDomain, worldDomain];
    sessionCfg.policy.menuDomains = ["menu"];
    sessionCfg.policy.gameplayDomains = ["world"];
    sessionCfg.policy.startInMainMenu = true;
    string cfgError;
    fixture.context.persistence().setLocalAuthority(true);
    assert(fixture.context.session().configure(sessionCfg, cfgError) == SessionStatus.success, cfgError);
    assert(fixture.context.session().enterMainMenu().ok());

    auto provider = new InMemoryUiDefProvider();
    assert(fixture.context.resources().add("game", provider));
    auto manager = new UiInterfaceManager(fixture.context, fixture.ui, fixture.bindings);
    scope (exit) manager.destroy();

    UiDefinitionAction makeAction(string ctrl, UiActionKind kind, string target = null)
    {
        UiDefinitionAction a;
        a.controlIdentifier = ctrl;
        a.kind = kind;
        a.target = target;
        return a;
    }

    UiDefinition menuDef;
    menuDef.identifier = "main-menu";
    menuDef.root = UiControlDescription(UiControlKind.column, "root");
    menuDef.root.children = [
        UiControlDescription(UiControlKind.button, "new-game"),
        UiControlDescription(UiControlKind.button, "pause-game"),
        UiControlDescription(UiControlKind.button, "resume-game"),
        UiControlDescription(UiControlKind.button, "toggle-pause"),
        UiControlDescription(UiControlKind.button, "to-menu"),
        UiControlDescription(UiControlKind.button, "apply-opts"),
        UiControlDescription(UiControlKind.button, "discard-opts"),
        UiControlDescription(UiControlKind.button, "reset-audio"),
        UiControlDescription(UiControlKind.button, "reset-all"),
        UiControlDescription(UiControlKind.button, "quit-btn"),
    ];
    menuDef.actions = [
        makeAction("new-game", UiActionKind.newGame),
        makeAction("pause-game", UiActionKind.pauseGame),
        makeAction("resume-game", UiActionKind.resumeGame),
        makeAction("toggle-pause", UiActionKind.togglePause),
        makeAction("to-menu", UiActionKind.returnToMainMenu),
        makeAction("apply-opts", UiActionKind.applySettings),
        makeAction("discard-opts", UiActionKind.discardSettings),
        makeAction("reset-audio", UiActionKind.resetSettings, "audio"),
        makeAction("reset-all", UiActionKind.resetSettings),
        makeAction("quit-btn", UiActionKind.quit),
    ];
    provider.defs["main-menu"] = menuDef;

    UiFailure failure;
    assert(validateUiDefinition(menuDef, failure) == UiStatus.success, failure.describe());
    UiDefinition bad = menuDef;
    bad.actions = [makeAction("reset-all", UiActionKind.resetSettings, "bad\0cat")];
    assert(validateUiDefinition(bad, failure) == UiStatus.invalidDescription);

    UiInterfaceHandle menu;
    assert(manager.instantiateResource("game://@ui:main-menu", UiInstantiateOptions.init, menu, failure) ==
        UiStatus.success, failure.describe());

    void click(string localId)
    {
        UiEvent ev;
        ev.control = manager.findControlInInterface(menu, localId);
        assert(ev.control.isValid(), localId);
        ev.kind = UiEventKind.activated;
        ev.source = UiActivationSource.pointer;
        fixture.ui.emitTyped(ev);
    }

    // New Game starts a fresh gameplay session; mutating gameplay state and restarting resets it.
    assert(fixture.context.session().state() == SessionState.mainMenu);
    click("new-game");
    assert(fixture.context.session().state() == SessionState.active);
    ulong firstGen = fixture.context.session().sessionGeneration();
    Domain world;
    assert(fixture.context.domains().lookup("world", world));
    import bluelava.core.entity_model : Entity, EntityConfig;
    EntityConfig playerCfg;
    playerCfg.name = "player";
    Entity player;
    assert(world.entities().create(playerCfg, player) == EntityStatus.success);
    assert(world.entities().count() == 1);

    // Pause, resume, and togglePause control gameplay session state cleanly.
    click("pause-game");
    assert(fixture.context.session().state() == SessionState.paused);
    click("resume-game");
    assert(fixture.context.session().state() == SessionState.active);
    click("toggle-pause");
    assert(fixture.context.session().state() == SessionState.paused);
    click("toggle-pause");
    assert(fixture.context.session().state() == SessionState.active);

    // Returning to menu tears down gameplay domains; New Game starts cleanly with reset state.
    click("to-menu");
    assert(fixture.context.session().state() == SessionState.mainMenu);
    assert(!fixture.context.domains().lookup("world", world));

    click("new-game");
    assert(fixture.context.session().state() == SessionState.active);
    assert(fixture.context.session().sessionGeneration() > firstGen);
    assert(fixture.context.domains().lookup("world", world));
    assert(world.entities().count() == 0);

    // Common game option functions: discard, apply, category reset, and full reset.
    auto config = fixture.context.configuration();
    PropertyValue val;
    assert(config.stageUserPreference(settingAudioMasterMuted,
        PropertyValue(PropertyValueKind.boolean, true)) == ManifestStatus.success);
    click("discard-opts");
    assert(config.get(settingAudioMasterMuted, val) && !val.booleanValue);

    assert(config.stageUserPreference(settingAudioMasterMuted,
        PropertyValue(PropertyValueKind.boolean, true)) == ManifestStatus.success);
    assert(config.stageUserPreference(settingWindowFullscreen,
        PropertyValue(PropertyValueKind.boolean, true)) == ManifestStatus.success);
    click("apply-opts");
    assert(config.get(settingAudioMasterMuted, val) && val.booleanValue);
    assert(config.get(settingWindowFullscreen, val) && val.booleanValue);

    click("reset-audio");
    assert(config.get(settingAudioMasterMuted, val) && !val.booleanValue);
    assert(config.get(settingWindowFullscreen, val) && val.booleanValue);

    click("reset-all");
    assert(config.get(settingWindowFullscreen, val) && !val.booleanValue);

    // Quit requests application exit cleanly.
    click("quit-btn");
    assert(fixture.context.session().exitRequested());
}

// Scripts and definitions set stacking orders. An order set at run time survives a reload and saved state.
unittest
{
    static final class DefinitionProvider : ResourceProvider, UiDefinitionProvider
    {
        UiDefinition definition;

        bool exists(ResourceId id) { return id.value == "menu"; }
        ResourceMetadata metadata(ResourceId id) { return ResourceMetadata(id); }
        OwnedResource retrieve(ResourceId id) { return OwnedResource(id); }
        void release(ResourceId id) {}
        void destroy() {}
        bool uiDefinitionExists(string id) { return id == "menu"; }
        bool loadUiDefinition(string id, out UiDefinition result, out string error)
        {
            result = definition;
            return id == "menu";
        }
        bool listUiDefinitions(out string[] identifiers, out string error)
        {
            identifiers = ["menu"];
            return true;
        }
    }

    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    auto provider = new DefinitionProvider();
    provider.definition.identifier = "menu";
    provider.definition.root.kind = UiControlKind.column;
    provider.definition.root.identifier = "root";
    provider.definition.root.hasStackingOrder = true;
    provider.definition.root.stackingOrder = 10;
    assert(fixture.context.resources().add("game", provider));
    auto manager = new UiInterfaceManager(fixture.context, fixture.ui, fixture.bindings);
    scope (exit) manager.destroy();
    auto functions = new ScriptUiApi(fixture.context, fixture.ui, fixture.bindings, manager).functions();

    UiInstantiateOptions options;
    options.instanceIdentifier = "pause";
    UiInterfaceHandle menu;
    UiFailure failure;
    assert(manager.instantiateResource("game://@ui:menu", options, menu, failure) == UiStatus.success,
        failure.describe());
    int order() { return fixture.ui.controls[manager.interfaceRoot(menu).value].stackingOrder; }
    assert(order() == 10);

    PersistenceCaptureContext capture;
    capture.policy.includeDomains = true;
    PersistenceRestoreContext restore;
    restore.engine = fixture.context;
    PersistenceEntry[] unchanged, raised;
    string error;
    assert(manager.captureState(capture, unchanged, error) == PersistenceStatus.success, error);

    auto handle = integerValue(cast(long) menu.value);
    auto result = invoke(functions, "ui_interface_set_stacking_order", handle, integerValue(25));
    assert(result.status == SULFUR_STATUS_SUCCESS && order() == 25, result.message);
    assert(manager.captureState(capture, raised, error) == PersistenceStatus.success, error);
    assert(manager.reloadInterface(menu, failure) == UiStatus.success, failure.describe());
    assert(order() == 25);

    assert(manager.restoreState(restore, unchanged, error) == PersistenceStatus.success, error);
    assert(order() == 10);
    provider.definition.root.stackingOrder = 12;
    assert(manager.reloadInterface(menu, failure) == UiStatus.success, failure.describe());
    assert(order() == 12);
    assert(manager.restoreState(restore, raised, error) == PersistenceStatus.success, error);
    assert(order() == 25);

    auto root = integerValue(cast(long) manager.interfaceRoot(menu).value);
    result = invoke(functions, "ui_set_stacking_order", root, floatingValue(-4));
    assert(result.status == SULFUR_STATUS_SUCCESS && order() == -4, result.message);
    foreach (name; ["ui_set_stacking_order", "ui_interface_set_stacking_order"])
    {
        result = invoke(functions, name, handle, integerValue(uiStackingOrderLimit + 1));
        assert(result.status != SULFUR_STATUS_SUCCESS);
        assert(result.message == name ~ ": a stacking order must be a whole number from -10000 to 10000",
            result.message);
        assert(invoke(functions, name, handle, floatingValue(1.5)).status != SULFUR_STATUS_SUCCESS);
        assert(invoke(functions, name, integerValue(9999), integerValue(1)).status != SULFUR_STATUS_SUCCESS);
    }

    ScriptCallResult createTree(sulfur_embed_value stackingOrder)
    {
        static sulfur_embed_pair pair(string key, sulfur_embed_value value)
        {
            sulfur_embed_pair created;
            created.key = key.ptr;
            created.key_size = key.length;
            created.value = value;
            return created;
        }
        auto pairs = [pair("kind", textValue("column")), pair("stackingOrder", stackingOrder)];
        sulfur_embed_value map;
        map.kind = SULFUR_EMBED_MAP;
        map.as.map.items = pairs.ptr;
        map.as.map.count = pairs.length;
        return invoke(functions, "ui_create_tree", integerValue(0), map);
    }

    result = createTree(floatingValue(7));
    assert(result.status == SULFUR_STATUS_SUCCESS, result.message);
    assert(fixture.ui.controls[result.value.as.i64].stackingOrder == 7);
    foreach (invalid; [floatingValue(7.5), floatingValue(double.nan), integerValue(-10_001), textValue("7")])
        assert(createTree(invalid).status != SULFUR_STATUS_SUCCESS);

    provider.definition.root.stackingOrder = uiStackingOrderLimit + 1;
    assert(validateUiDefinition(provider.definition, failure) == UiStatus.invalidDescription);
}
