# src/settings/ — tweak settings screens and native-settings integration

Everything settings-related lives here. Two distinct layers — pick the right one for the table you're touching:

| You're changing… | Use | Never |
|---|---|---|
| A **tweak-owned** screen (Apollo Reborn root, Deleted Comments, Translation, …) | `ApolloSettingsForm` — declare rows in `-buildForm` | Hand-roll `numberOfRows`/`cellForRow` switches or index arithmetic |
| Apollo's **native** Settings > General screen, or its General > Mark Read / Hiding Posts sub-screen (Eureka forms we don't own) | `ApolloSettingsGeneralTable` — register a hide matcher or row injection in your `%ctor`; Mark Read / Hiding Posts hides rows at runtime, so it only takes an appended row (`ApolloNativeSettingsAppendRow`) or an appended section (`ApolloNativeSettingsAppendSection`) | `%hook` that screen's table delegate/dataSource methods (two remappers desync index spaces — the PR #570 bug class) |

The ••• menus' item order/visibility (Interface → Action Menus) is modelled in `src/ApolloActionMenuLayout.{h,m}` and applied by that same action-menu owner — a new tweak row only needs a catalogue entry there (keyed by its spec identifier) to become reorderable/hideable; a native row is catalogued by its Action kind.

The text editor toolbar's button order/visibility (Interface → Customize Editor Toolbar) is modelled in `src/ApolloEditorToolbarLayout.{h,m}`, applied by `src/ApolloEditorToolbar.xm` (classic) and `src/ApolloComposerGlassToolbar.xm` (Liquid Glass). A button a feature adds to that toolbar stays in its place until it gets a catalogue entry there; the entry makes it reorderable/hideable. Host test: `tests/run_editor_toolbar_layout_tests.sh`.

Other native screens have their own single owners: the Settings root and About injections live in `src/settings/ApolloSettings.xm`, the Filters screen in `src/ApolloFiltersBlocksInject.xm`, the Appearance screen (the Theme Manager row plus the switches appended to native sections — Color Flairs, Bold Post Titles) in `src/ApolloThemeManagerIntegration.xm`, and Apollo's "..." action-menu sheet (`_TtC6Apollo16ActionController`, both the Liquid Glass `UIMenu` and the legacy table sheet) in `src/ApolloActionMenu.{h,xm}` — register a row spec in your `%ctor` via `ApolloActionMenuRegister()`, don't `%hook` that class's table methods yourself. One remapper per screen, always.

## Adding a new tweak setting (the 5-step recipe)

1. **Key** — `UDKey*` constant in `src/UserDefaultConstants.h`, with a comment saying what it does and its default.
2. **Global** — `s*` BOOL/NSInteger in `src/ApolloState.{h,m}` (the header's `extern "C"` block; .xm consumers are ObjC++).
3. **Default + load** — register the default in `Tweak.xm`'s `registerDefaults` dictionary and read it into the global in the same `%ctor` block as its neighbors. Prefer `@YES` there over inverted-key tricks for default-on.
4. **Row** — add an `ApolloSettingsRow` to the right screen's `-buildForm`. For a plain toggle that's 5 lines (see any converted screen). Conditional row? Set `.visible` and call `[self visibilityDidChange]` from whatever toggle drives it — never compute indices.
5. **Consume** — read the `s*` global from your feature module.
6. **New dot** — list a brand-new row in `ApolloNewSettingsListed()` (`ApolloNewSettings.m`) under `// Next release`, as the row titles tapped from Settings: `[ApolloNewSetting settingAtPath:@[@"Apollo Reborn", @"iPhone Duo", @"Landscape Layout"]]`. Pass `available:` when the row only shows on some devices or builds.

7. **Other languages** — add the row's text to `Resources/AppLanguage-en.json` (see "Text in other languages").

### Text in other languages

Settings → Apollo Reborn → Language shows the whole app in another language, or follows the iPhone. The code stays in plain English: `src/localization/ApolloAppLanguageHooks.xm` swaps each piece of UI text for its translation as it reaches a label, button, menu or Texture node, and code that reads a label back still gets the English. So **never** wrap text in a lookup, and never compare a title with anything but its English.

`Resources/AppLanguage-en.json` lists the app's text (the value is a hint for translators, or `""`), and `Resources/AppLanguage-<code>.json` maps the same keys to a translation. When you add or change text people can see:

1. `python3 scripts/localization/new_strings.py apollo-reborn/main` lists what your branch adds. Add the ones that show on screen to `AppLanguage-en.json`, and drop keys whose text is gone.
2. Text that changes is a placeholder: `{0}` for words, `{#0}` for a number (`"{#0} comments in r/{1}"` for `%lu comments in r/%@`). A sentence built from two strings is found piece by piece.
3. Add translations if you can. A key a language doesn't have stays in English, so a missing one doesn't block a PR, unless a line like `Show {0}` would translate half of it (the test in step 4 names those). A number that changes the noun takes plural forms: `{"one": "{#0} Kommentar", "other": "{#0} Kommentare"}` (Russian and Polish also need `few` and `many`).
4. `tests/run_app_language_tests.sh` checks every file: known keys, the same placeholders, the plural forms.

A label that shows Reddit's words (a title, a username, a subreddit) must not be translated: mark it with `ApolloSpellingSetExcluded(label, YES)`, or list a Texture node in `ApolloUserContentNodes()`. To find gaps in the simulator, launch with `SIMCTL_CHILD_APOLLO_APP_LANGUAGE=pseudo`, which puts `[brackets]` around everything that is translated.

To add a language to the app, add its JSON file and its code to `ApolloAppLanguagesIncluded()`. Every other iPhone language is made on the phone when someone picks it, by translating the English list with Google once.

### New-setting dots

A listed setting gets a dot in the leading margin of its own row and of every row leading to it, until its row is tapped once (the row itself, its switch or its menu). A new app icon (`@[@"App Icon", <pack>, <icon>]`) clears once its pack has been opened and left instead, since tapping an icon changes the app icon; the pack opens at its first new icon. The dots are matched by row title, so a listed path must use the rows' exact titles. They work on the tweak's form screens, the Settings root, General and its Mark Read / Hiding Posts sub-screen, Appearance, and Filters & Blocks. A screen titled differently from the row that opens it needs an entry in `ApolloNewSettingsScreenRows()`. Only brand-new rows are listed, not settings that changed or were fixed. `available:` can follow other settings (the row only shows with another switch on); a form's `-visibilityDidChange` redraws the dots. A new install counts every listed setting as seen; an update shows them all. The release skill relabels the `// Next release` group and drops groups two releases old.

To try it in the simulator, pass paths separated by `;` through `SIMCTL_CHILD_APOLLO_NEW_SETTINGS` (sim builds only). A launch without it prunes the seen list, so every passed path shows again on the next launch that has it. Host test: `tests/run_new_settings_tests.sh`.

**Launch-time exception:** `UDKeyLiquidGlassEnabled` is registered and latched in
`ApolloCommon.m`’s `+load`, before UIKit selects its design and before Logos
constructors install appearance-specific hooks. Its switch saves only the next
launch’s preference; never reload `sLiquidGlassEnabled` during a running session.

Do **not** add the setting to `ApolloBackupRestore.m`'s statics re-sync block: settings ride `standardUserDefaults`, so they're in Backup/Restore for free, and restore always force-exits (`exit(0)`) so `%ctor` re-reads everything on relaunch. The re-sync list is intentionally partial.

## ApolloSettingsForm quick reference

### Setup Assistant

`ApolloSetupAssistant` is a four-page modal UIKit pager (connect/restore, starting
point, appearance, summary), with decorative artwork, swipe navigation and a
fixed footer. All Settings/search/deep-link entry points present the same sheet.
Its optional feature and privacy details use the shared form layer.
`ApolloSetupPreset` owns the Foundation-only preset maps and the first-launch
classification. The bootstrap snapshots persistent domains
in `+load`, before constructor migrations/unlock flags can make a new install
look configured. Existing preference domains are conservatively excluded from
automatic onboarding; the Settings route `setup-assistant` stays available and
starts with **Keep My Settings** for existing users.

Preset, appearance and privacy choices live in a draft until Finish. Credentials
and explicitly requested backup operations use their existing save/restore flows.
Finish writes ordinary defaults once and requests one clean restart when effective
values changed; no preset is reapplied on an upgrade. Liquid Glass's latched global
is never changed live. A successful restore marks setup complete even for old or
mid-setup backups. Skip suppresses automatic setup without applying the draft.

Keep authentication, privacy, filters, sound, experimental services, AI and
translation out of feature presets. If adding a preset-owned feature, put its key
in **every** map so selecting Classic can reverse Full Featured. Changes to the
map and launch policy are checked by `tests/run_setup_preset_tests.sh`.

Manual verification: use a separate simulator/bundle ID with an empty data domain;
check welcome appears without What's New/update prompts, each preset changes the
sample and checkmark without writing its defaults, Back preserves the draft,
Skip survives relaunch, Finish persists the chosen map and reopens without setup,
and existing/restored preferences never trigger automatic onboarding. Run the
Settings route again: Keep My Settings + Keep Current Appearance must preserve
customisations. Exercise privacy disclosure on screen, supported/unsupported Glass
builds, light/dark, Dynamic Type and iPad rotation. Account sign-in and backup import
should be validated with private test credentials/backups outside the repository.

### Form API

Full API docs in `ApolloSettingsForm.h`. The load-bearing rules:

- **Indices are derived, never computed.** The dataSource serves a visibility snapshot; `visible` blocks are only evaluated at load and inside `visibilityDidChange` (which diffs and animates the insert/delete for you). Refer to rows by identity: `reloadRowWithID:`, `cellForRowID:` (also your popover `sourceView` anchor), `indexPathForRowID:`.
- **Row kinds**: `switchRow` (isOn/onToggle blocks, optional `.enabled`), `valueRow` (detail block; Value1), `disclosureRow` (push block), `buttonRow` (accent action text), `customRow` (escape hatch — the block owns the cell). Blocks are retained by the VC via the row model — capture `weakSelf`, not `self`, or you leak the screen.
- **`ApolloSettingsPresentPicker`** replaces the hand-rolled "(Current)" action sheets. It fires `apply` on ANY pick **including re-picking the current option** (legacy sheet semantics some handlers rely on) — apply blocks must be idempotent. Sheets needing a message body or extra actions stay bespoke; anchor them to `cellForRowID:`.
- **Dynamic row lists** (rows generated per data item inside `buildForm`, like Translation's skip-languages): refresh with `rebuildSectionContainingRowID:withRowAnimation:`, not `rebuildForm` — a full `reloadData` reconfigures every section's cells and clobbers in-progress text-field edits elsewhere on the screen.
- **When to reach for `customRow`**: bespoke cells (preview cards, status subtitles, centered labels), text-field rows (keep the tag-based `UITextFieldDelegate` machinery — it's index-immune by design), and anything whose color must NOT be the accent (e.g. destructive red — `buttonRow` tags the cell for accent action text).
- **The form owns plain-string footer heights.** It measures each footer's real view once it is displayed and serves that from `heightForFooterInSection:` (UIKit's own number is a title-only estimate that every updates pass puts back on the off-screen footers; a footer sized short rides UP over the rows above it). If your screen overrides `heightForFooterInSection:`, return `[super tableView:heightForFooterInSection:]` for sections whose footer is a plain string, and if you override `willDisplayFooterView:`, call super.
- **Don't reload from `viewWillAppear:`.** A cancelled interactive swipe-back calls it again as the gesture ends, and a `reloadData`, `rebuildForm` or `reloadRowWithID:` there goes through UIKit's post-update scroll restore, which moves the list when the top edge of the screen sits inside a section footer. To pick up state that changed while the screen was off-stack, update the affected cells in place (`cellForRowID:` returns the visible cell, or one UIKit prefetched).
- **Section titles catch up with the theme on return.** The base styles section headers and footers in `willDisplayHeaderView:`/`willDisplayFooterView:`, and calls those again from `viewWillAppear:` for the ones the screen is showing, so a screen that was covered while the theme changed doesn't keep the old colour or font. When their fonts changed too, it runs one updates pass once the transition is over so the table takes their new heights, with the rows on screen kept where they are (the form measures its footers again in that pass). If your screen overrides those two methods, keep what they do safe to run twice.
- **A glyph or other styling in a section title**: set the section's `headerDisplay`/`footerDisplay` block instead of overriding `willDisplayHeaderView:`/`willDisplayFooterView:` with section numbers. The block runs on every display, after the theme styling and again on a restyle pass, so build the label from the model's text, not the label's (which may already hold the glyph). Accessibility the block sets is cleared when the view is reused for another section. Footer heights are still measured from the plain footer string.
- **Adding or removing rows while the list is scrolled** (an edit on this screen): wrap the rebuild in `performUpdateKeepingVisibleRowsInPlace:`. The same restore moves the list after a reload or batch update whenever the top edge of the screen is inside a section footer; this puts the rows that were on screen back where they were.
- **Theming is automatic** via the `ApolloSettingsTableViewController` base (accent walk in `willDisplayCell`); don't hand-tint.
- **Typography follows Apollo's Appearance setting** through `ApolloSettingsFont` and the shared base controller. Use semantic text styles for custom labels. When measuring custom attributed footers, use `ApolloSettingsFont(style, self.traitCollection)` for both measurement and rendering. `ApolloCustomTextSize` is **one-based** (1 = Extra Small, 4 = Large, 7 = XXX Large); verify against native rows rather than assuming Swift case indices are persisted raw values. Primary text uses Apollo's palette, including the softer gray in Pure Black mode.
- **Classic row spacing**: standard rows and title-only hub navigation rows use `ApolloSettingsClassicRowHeight`, matching Apollo's native rows at every text size (UIKit's standard row height for the system size, 44pt at Large, held at its XXX Large height at the accessibility sizes unless Apollo's own text is that large, or about two line heights when Apollo's Text Size slider is larger) while measuring wrapped text. UIKit's automatic sizing otherwise gives some plain navigation rows a 52pt minimum. Real subtitles and custom layouts retain automatic sizing; explicit `row.height` blocks remain authoritative. Liquid Glass retains its existing sizing.
- **Testing**: no automated tests. When touching conditional rows, manually exercise the full flag matrix in the sim (`scripts/run-in-sim.sh`) with the section ON SCREEN while toggling — the insert/delete path, not just relaunch.

## Native Settings > General (Eureka) facts

Apollo's native settings screens are Eureka `FormViewController`s (Eureka ~5.5, an embedded framework in the IPA).

RE facts that make `ApolloSettingsGeneralTable`'s NSProxy approach safe (full verification notes in `ApolloSettingsGeneralTable.xm`'s header — re-check them on any base-IPA bump):

- Eureka indexes `form[indexPath.section][indexPath.row]` with **no bounds guard** — any unmapped index path reaching it is an `NSRangeException`. That's why exactly one owner may remap that screen's index space.
- Eureka touches the table's `delegate`/`dataSource` only in `viewDidLoad`'s nil-guards, never reads them back for dispatch, and never casts them; cells find their VC by walking the **responder chain**, and `form.delegate` is Eureka's own Form→VC link. That's what makes delegate interposition safe.
- The General form is built exactly once per VC instance (its hidden-conditions use empty tag arrays — evaluated once, no observers), so a single viewDidLoad scan is sound.
- Eureka caches each row's value on its Row object. Writing a defaults key under a live SwitchRow does **not** update it — flip the visible `UISwitch` and `sendActionsForControlEvents:UIControlEventValueChanged` so Eureka processes a real value change (the "cross-flip stops working" lesson from PR #570; see `PPCSTurnNativeRememberSubredditSortOff`).
- Rows have no stable tags; match by trimmed title via `ApolloGeneralTableCellHasTitle` (handles custom-label cells). Anchors are fail-soft: no match → the native screen is left untouched.
