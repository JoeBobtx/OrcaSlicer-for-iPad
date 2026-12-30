import UIKit

/// `FLOW_ONLY=<names>` (Scripts/app-run-flow.sh, launch argument `-orcaFlowOnly`): run one step group, or
/// one step, by name on the two fixtures instead of the whole ~10-minute flow. Names are comma-separated
/// and run in order. A group name runs all of its steps. A step name runs its group with every other
/// step's block skipped (`want`); in a group whose blocks are not gated yet, the whole group runs.
/// The import, slice, preview and export steps and the window-layout steps at the end live inline in
/// `run` and run only in the full flow.
extension ScriptedFlow {
    struct FlowGroup {
        let name: String
        let steps: [String]
        let run: @MainActor (MainViewController) async -> Void
    }

    /// The step groups in full-flow order. `steps` must list every check the group reports: a FLOW_ONLY
    /// run fails "flow-only" when a group reports a step that is not listed, so the table can't drift.
    static let flowGroups: [FlowGroup] = [
        FlowGroup(name: "settings", steps: ["settings-load", "settings-edit", "settings-reason", "settings-reason-popover",
                                            "settings-unsaved", "settings-save-as"], run: settingsSteps),
        FlowGroup(name: "mirror", steps: ["mirror-save", "mirror-secrets", "mirror-unchanged", "mirror-delete"], run: mirrorSteps),
        FlowGroup(name: "preset-errors", steps: ["preset-save-error", "preset-delete-error"], run: presetErrorSteps),
        FlowGroup(name: "printer-selection", steps: ["printer-select"], run: printerSelectionSteps),
        FlowGroup(name: "host", steps: ["physical-printer", "send", "device", "send-disabled"], run: hostSteps),
        FlowGroup(name: "contract", steps: ["contract-presets", "contract-settings", "contract-project", "contract-slice",
                                            "contract-hosts", "contract-cloud"], run: contractSteps),
        FlowGroup(name: "fix", steps: ["keys-move", "add-instance", "clone", "name-check", "send-storage", "load-error",
                                       "extruder-groups", "extruder-dirty", "printer-cancel", "printer-sheet-buttons",
                                       "menu-edit-view", "menu-exports", "open-external", "drag-commit", "drag-unselected",
                                       "drag-empty-bed", "plate-type", "step-import", "new-asks", "view-cube-off", "legend-roles",
                                       "export-sliced", "preview-reslices", "preview-stale-hidden", "slice-stale",
                                       "settings-follow-preset", "drag-after-rest", "drag-after-rest-busy", "tap-busy", "menu-busy"], run: fixSteps),
        FlowGroup(name: "round6", steps: ["keys-plate", "gizmo-drag", "ctx-export", "reload", "object-settings", "part-rows",
                                          "filament-override", "plate-tap", "import-svg", "bed-shape", "filament-basic",
                                          "legend-full"], run: round6Steps),
        FlowGroup(name: "partc", steps: ["view-toggles", "lay-on-face", "plate-settings", "cut", "duplicate-plate", "move-align",
                                         "assembly-view", "keys-instances", "keys-rotate", "keys-held-arrow", "keys-filament",
                                         "keys-reload", "double-tap-panel", "canvas-fit", "plate-other-layers"], run: partCSteps),
        FlowGroup(name: "partc-checks", steps: ["keys-canvas", "keys-arrow-variants", "view-flags", "view-projection",
                                                "plate-icons-tap", "plate-menu-items", "plate-move-objects", "select-all-plates",
                                                "move-drop", "plate-bed-type"], run: partCChecks),
        FlowGroup(name: "section", steps: ["section-view"], run: partCSection),
        FlowGroup(name: "look", steps: ["look-outside", "look-view-flags"], run: partCLook),
        FlowGroup(name: "tier4", steps: ["coords-object", "rotate-reset-relative", "cut-flip-warnings"], run: partCTier4),
        FlowGroup(name: "parts", steps: ["part-coords"], run: partCParts),
        FlowGroup(name: "round6-app2", steps: ["bed-shape-stl", "remove-instance", "view-default", "print-actions", "slice-mode",
                                               "legend-cost"], run: round6App2Steps),
        FlowGroup(name: "project", steps: ["project", "thumbnail-malformed", "thumbnail"], run: projectSteps),
        FlowGroup(name: "cloud", steps: ["cloud-login", "cloud-login-failed", "cloud-pull-only", "cloud-download-only", "cloud-uploads-list", "cloud-pull",
                                         "mirror-pull", "cloud-pull-lists", "cloud-pull-select", "cloud-conflict", "cloud-bundles", "cloud-keep", "cloud-autosync",
                                         "cloud-expired", "cloud-logout", "cloud-logout-lists"], run: cloudSteps),
        FlowGroup(name: "bed-exclude", steps: ["bed-exclude"], run: bedExcludeSteps),
        // Groups that only FLOW_ONLY runs (not in the full flow).
        FlowGroup(name: "look2", steps: ["look2"], run: partCLook2),
        FlowGroup(name: "look3", steps: ["look3"], run: partCLook3),
        FlowGroup(name: "return", steps: ["return"], run: partCReturn),
        FlowGroup(name: "ip6", steps: ["validation-link", "validation-jump", "validation-warning-jump", "double-tap", "second-finger", "tower-drag", "gravity-arrow",
                                       "overhang-below"], run: partCIP6),
        FlowGroup(name: "t1", steps: t1Steps, run: partCT1),
        FlowGroup(name: "t2", steps: ["t2-labels"], run: partCT2),
        FlowGroup(name: "ip4", steps: ["focus-switcher", "realistic-view"], run: partCIP4),
        FlowGroup(name: "t3", steps: t3Steps, run: partCT3),
        FlowGroup(name: "t4", steps: t4Steps, run: partCT4),
        FlowGroup(name: "t6", steps: t6Steps, run: partCT6),
        FlowGroup(name: "t7", steps: t7Steps, run: partCT7),
        FlowGroup(name: "t61", steps: t61Steps, run: partCT61),
        FlowGroup(name: "t9", steps: t9Steps, run: partCT9),
        FlowGroup(name: "t5", steps: t5Steps, run: partCT5),
        FlowGroup(name: "t11", steps: t11Steps, run: partCT11),
        FlowGroup(name: "t12", steps: t12Steps, run: partCT12),
        FlowGroup(name: "t12b", steps: t12bSteps, run: partCT12b),
        FlowGroup(name: "t58b", steps: t58bSteps, run: partCT58b),
        FlowGroup(name: "t13", steps: t13Steps, run: partCT13),
        FlowGroup(name: "t14", steps: t14Steps, run: partCT14),
        FlowGroup(name: "t36", steps: t36Steps, run: partCT36),
        FlowGroup(name: "t16", steps: t16Steps, run: partCT16),
        FlowGroup(name: "t37", steps: t37Steps, run: partCT37),
        FlowGroup(name: "t33", steps: t33Steps, run: partCT33),
        FlowGroup(name: "t32", steps: t32Steps, run: partCT32),
        FlowGroup(name: "t56", steps: t56Steps, run: partCT56),
        FlowGroup(name: "t17", steps: t17Steps, run: partCT17),
        FlowGroup(name: "t15", steps: t15Steps, run: partCT15),
        FlowGroup(name: "t20", steps: t20Steps, run: partCT20),
        FlowGroup(name: "t21", steps: t21Steps, run: partCT21),
        FlowGroup(name: "t42", steps: t42Steps, run: partCT42),
        FlowGroup(name: "t43", steps: t43Steps, run: partCT43),
        FlowGroup(name: "t44", steps: t44Steps, run: partCT44),
        FlowGroup(name: "t45", steps: t45Steps, run: partCT45),
        FlowGroup(name: "t27", steps: t27Steps, run: partCT27),
        FlowGroup(name: "t25", steps: t25Steps, run: partCT25),
        FlowGroup(name: "t46", steps: t46Steps, run: partCT46),
        FlowGroup(name: "name", steps: nameSteps, run: partCName),
        FlowGroup(name: "t29", steps: t29Steps, run: partCT29),
        FlowGroup(name: "t39", steps: t39Steps, run: partCT39),
        FlowGroup(name: "t28", steps: t28Steps, run: partCT28),
        FlowGroup(name: "t18", steps: t18Steps, run: partCT18),
        FlowGroup(name: "t51", steps: t51Steps, run: partCT51),
        FlowGroup(name: "restore", steps: restoreSteps, run: partCRestore),
        FlowGroup(name: "t52", steps: t52Steps, run: partCT52),
        FlowGroup(name: "t63", steps: t63Steps, run: partCT63),
        FlowGroup(name: "t64", steps: t64Steps, run: partCT64),
        FlowGroup(name: "t65", steps: t65Steps, run: partCT65),
        FlowGroup(name: "t67", steps: t67Steps, run: partCT67),
        FlowGroup(name: "reload", steps: reloadSteps, run: partCReload),
        FlowGroup(name: "t68", steps: t68Steps, run: partCT68),
        FlowGroup(name: "t69", steps: t69Steps, run: partCT69),
        FlowGroup(name: "t70", steps: t70Steps, run: partCT70),
        FlowGroup(name: "t71", steps: t71Steps, run: partCT71),
        FlowGroup(name: "t72", steps: t72Steps, run: partCT72),
        FlowGroup(name: "t73", steps: t73Steps, run: partCT73),
        FlowGroup(name: "t74", steps: t74Steps, run: partCT74),
        FlowGroup(name: "t75", steps: t75Steps, run: partCT75),
        FlowGroup(name: "t76", steps: t76Steps, run: partCT76),
        FlowGroup(name: "t77", steps: t77Steps, run: partCT77),
        FlowGroup(name: "t78", steps: t78Steps, run: partCT78),
        FlowGroup(name: "t79", steps: t79Steps, run: partCT79),
        FlowGroup(name: "t81", steps: t81Steps, run: partCT81),
        FlowGroup(name: "t83", steps: t83Steps, run: partCT83),
        FlowGroup(name: "t84", steps: t84Steps, run: partCT84),
        FlowGroup(name: "t86", steps: t86Steps, run: partCT86),
        FlowGroup(name: "t87", steps: t87Steps, run: partCT87),
        FlowGroup(name: "t88", steps: t88Steps, run: partCT88),
        FlowGroup(name: "sidebar", steps: sidebarSteps, run: partCSidebar),
        FlowGroup(name: "menubar", steps: menuBarSteps, run: partCMenuBar),
        FlowGroup(name: "t54", steps: t54Steps, run: partCT54),
        FlowGroup(name: "t53", steps: t53Steps, run: partCT53),
        FlowGroup(name: "t41", steps: t41Steps, run: partCT41),
        FlowGroup(name: "t47", steps: t47Steps, run: partCT47),
        FlowGroup(name: "d60", steps: d60Steps, run: partCD60),
        FlowGroup(name: "d61", steps: d61Steps, run: partCD61),
        FlowGroup(name: "t34", steps: t34Steps, run: partCT34),
        FlowGroup(name: "save", steps: saveSteps, run: partCSave),
        FlowGroup(name: "page-trust", steps: pageTrustSteps, run: partCPageTrust),
        FlowGroup(name: "t35", steps: t35Steps, run: partCT35),
        FlowGroup(name: "t30", steps: t30Steps, run: partCT30),
        FlowGroup(name: "t26", steps: t26Steps, run: partCT26),
        FlowGroup(name: "t22", steps: t22Steps, run: partCT22),
        FlowGroup(name: "t19", steps: t19Steps, run: partCT19),
        FlowGroup(name: "t38", steps: t38Steps, run: partCT38),
        FlowGroup(name: "t23", steps: t23Steps, run: partCT23),
        FlowGroup(name: "t31", steps: t31Steps, run: partCT31),
    ]

    /// The one step a FLOW_ONLY run asked for, while its group runs; nil runs every step.
    private(set) static var onlyStep: String?

    /// A gated step block: true unless FLOW_ONLY asked for a step that is not among `steps`.
    static func want(_ steps: String...) -> Bool {
        guard let only = onlyStep else { return true }
        return steps.contains(only)
    }

    /// Runs the FLOW_ONLY names in order (group names first, then step names), then checks that every
    /// requested step reported and that each group reported only the steps its table row lists.
    static func runOnly(_ vc: MainViewController, _ names: String) async {
        for name in names.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
            let group = flowGroups.first { $0.name == name }
            guard let g = group ?? flowGroups.first(where: { $0.steps.contains(name) }) else {
                check("flow-only", false, "unknown group or step \(name)")
                continue
            }
            onlyStep = group == nil ? name : nil
            let before = reportedSteps.count
            await g.run(vc)
            onlyStep = nil
            let reported = Array(reportedSteps[before...])
            let strays = Set(reported).subtracting(g.steps).sorted()
            let missing = group == nil ? (reported.contains(name) ? [] : [name]) : []
            check("flow-only", strays.isEmpty && missing.isEmpty && !reported.isEmpty,
                  "\(name) → group \(g.name): \(Set(reported).count) step(s) reported"
                  + (strays.isEmpty ? "" : "; not in the table: \(strays.joined(separator: ", "))")
                  + (missing.isEmpty ? "" : "; \(name) did not report"))
        }
    }
}
