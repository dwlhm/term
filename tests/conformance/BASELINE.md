# Modern terminal baseline

Term's target is the **Core**, **Modern** and **Unicode** tiers of terminfo.dev's
"Terminal Baseline 2026" (https://terminfo-dev.pages.dev/baseline/core,
`/baseline/modern`, `/baseline/unicode`; lists read 2026-12-07). The Rich tier
(advanced kitty graphics, OSC 66, OSC 1337 files) is out of scope for now.

terminfo.dev only defines *which* features are in scope. The behaviour each one
must have comes from its spec (VT510, xterm ctlseqs, the protocol's own page),
and each feature is pinned as a case in this directory or by esctest2.

Status:

- `pass`: a case or an esctest class passes. The evidence column names it.
- `gap`: a case or esctest test fails. The evidence column names it.
- `none`: no case checks it yet. It needs a case before anything else.
- `n/a`: not a terminal behaviour Term can conform to, with the reason given.

esctest numbers are `passed/total` for the class, from
`scripts/conformance/esctest.sh` at esctest2 `82893b9`. Where a class has
failures, the failing tests that fall outside the baseline are named so they
are not mistaken for baseline gaps.

## Summary

| Tier | pass | gap | none | n/a | total |
|---|---|---|---|---|---|
| Core | 79 | 0 | 0 | 1 | 80 |
| Modern | 66 | 0 | 0 | 3 | 69 |
| Unicode | 8 | 0 | 0 | 0 | 8 |

## Core (80)

| # | Feature | Status | Evidence |
|---|---|---|---|
| 1 | Bold (SGR 1) | pass | `sgr.basic` |
| 2 | Faint/dim (SGR 2) | pass | `sgr.basic` |
| 3 | Italic (SGR 3) | pass | `sgr.basic` |
| 4 | Underline (SGR 4) | pass | `core.sgr.4-underline` |
| 5 | Inverse video (SGR 7) | pass | `sgr.basic` |
| 6 | Hidden (SGR 8) | pass | `sgr.basic` |
| 7 | Strikethrough (SGR 9) | pass | `sgr.basic` |
| 8 | Standard fg (SGR 30-37) | pass | `core.sgr.30-37`, `core.sgr.37-apart-from-39` |
| 9 | Standard bg (SGR 40-47) | pass | `core.sgr.40-47`, `core.sgr.40-apart-from-49`, `core.bce.black` |
| 10 | Default fg (SGR 39) | pass | `core.sgr.39` |
| 11 | Default bg (SGR 49) | pass | `core.sgr.49` |
| 12 | Reset bold/dim (SGR 22) | pass | `sgr.resets` |
| 13 | Reset underline (SGR 24) | pass | `sgr.resets` |
| 14 | Reset inverse (SGR 27) | pass | `sgr.resets` |
| 15 | Reset italic (SGR 23) | pass | `sgr.resets` |
| 16 | Reset all (SGR 0) | pass | `core.sgr.0-reset-all`, `core.sgr.empty-is-0` |
| 17 | Hide cursor (DECTCEM) | pass | `core.dectcem.hide-show`, `core.dectcem.decrqm` |
| 18 | CUP | pass | esctest CUPTests 6/6 |
| 19 | CUU | pass | esctest CUUTests 5/5 |
| 20 | CUD | pass | esctest CUDTests 5/5 |
| 21 | CUF | pass | esctest CUFTests 5/5 |
| 22 | CUB | pass | esctest CUBTests 5/7; the 2 failures are reverse wrap (mode 45), outside the baseline |
| 23 | Cursor home | pass | esctest CUPTests |
| 24 | DECSC | pass | `decsc.*`, `core.decstr.saved-cursor-home`; esctest DECRCTests 9/10, see the note below |
| 25 | CUP at screen boundaries | pass | esctest CUPTests |
| 26 | CUU stops at top | pass | esctest CUUTests |
| 27 | CUD stops at bottom | pass | esctest CUDTests |
| 28 | CUP with DECOM | pass | esctest DECSET_DECOM_Tests 3/3 |
| 29 | VPA (CSI d) | pass | esctest VPATests 4/4 |
| 30 | CPL (CSI F) | pass | `core.cpl.stops-at-top-margin`, `core.cpl.above-region-to-first-line`; esctest CPLTests 3/5: the 2 failures set DECLRMM, outside the baseline (see the note below) |
| 31 | HPA (CSI \`) | pass | esctest HPATests 4/4 |
| 32 | EL 0 | pass | esctest ELTests 6/7; the failure is ISO protection (SPA/EPA), outside the baseline |
| 33 | EL 1 | pass | esctest ELTests |
| 34 | EL 2 | pass | esctest ELTests |
| 35 | ED 1 | pass | esctest EDTests 9/10; the failure is ISO protection |
| 36 | ED 2 | pass | esctest EDTests |
| 37 | ED 0 | pass | esctest EDTests |
| 38 | ED 3 | pass | `core.ed.3-erases-history`, `core.ed.3-keeps-screen`, `kgp.erase.ed3-*` (kitty images on the screen stay); esctest ED_3 |
| 39 | ECH | pass | esctest ECHTests 5/6; the failure is ISO protection |
| 40 | EL erases with bg colour (BCE) | pass | `core.bce.el`, `core.bce.ed`, `core.bce.direct` (xterm-256color advertises `bce`) |
| 41 | ED at scroll region boundary | pass | `core.ed.ignores-region-below`, `core.ed.ignores-region-above`, `core.ed.2-ignores-region` |
| 42 | Enter alt screen (?1049 h) | pass | `1049.enter-clears` |
| 43 | Exit alt screen (?1049 l) | pass | `1049.exit-restores` |
| 44 | Reverse video (DECSCNM) | pass | `core.decscnm.decrqm`, `core.decscnm.keeps-cells`, `core.decscnm.ris-resets`, `core.decscnm.reaches-viewer`; esctest DECRQM_DEC_DECSCNM |
| 45 | Auto-wrap (DECAWM) | pass | esctest DECSET_DECAWM_Tests 6/6 |
| 46 | Scrollback accumulates | pass | `core.scrollback.accumulates` |
| 47 | Total line count | pass | `core.scrollback.total-lines` |
| 48 | SU | pass | esctest SUTests 9/9 |
| 49 | SD | pass | esctest SDTests 9/9 |
| 50 | RI | pass | esctest RITests 7/7 |
| 51 | DECSTBM | pass | esctest DECSTBMTests 11/11 |
| 52 | Alt screen separate scrollback | pass | `core.alt.no-scrollback` |
| 53 | DECSTBM constrains scrolling | pass | esctest DECSTBMTests |
| 54 | DECSTBM reset to full screen | pass | esctest DECSTBMTests |
| 55 | Basic text rendering | pass | every esctest checksum test |
| 56 | Text wraps at width | pass | esctest DECSET_DECAWM_Tests |
| 57 | CJK wide chars (2 cols) | pass | `core.wide.cjk-2-cols`, `core.wide.cjk-wraps` |
| 58 | Tab stops | pass | esctest HTSTests, TBCTests, CHTTests |
| 59 | Tab Stops (HT) | pass | as 58 |
| 60 | CR | pass | esctest CRTests 3/5; the 2 failures need DECLRMM, outside the baseline |
| 61 | LF | pass | esctest LFTests 6/6 |
| 62 | BS | pass | esctest BSTests 8/15; the 7 failures are reverse wrap (45) and DECLRMM |
| 63 | IND | pass | esctest INDTests 7/7 |
| 64 | NEL | pass | esctest NELTests 6/7; the failure needs DECLRMM |
| 65 | RI at scroll top | pass | esctest RITests |
| 66 | Overwrite at cursor | pass | every esctest checksum test |
| 67 | HTS (ESC H) | pass | esctest HTSTests 2/2 |
| 68 | TBC (CSI g) | pass | esctest TBCTests 4/4 |
| 69 | CHT (CSI I) | pass | esctest CHTTests 3/3 |
| 70 | CBT (CSI Z) | pass | esctest CBTTests 3/4; CBT_IgnoresRegion needs DECLRMM |
| 71 | SGR 0 clears attributes | pass | `core.sgr.0-in-list`, `core.sgr.0-then-text` |
| 72 | RIS | pass | `core.ris.main-screen`; esctest RISTests 6/8 (RIS_ResetDECCOLM and RIS_ResetTitleMode are outside the baseline) |
| 73 | DECSTR | pass | `core.decstr.cursor-stays`, `core.decstr.saved-cursor-home`; esctest DECSTRTests 11/11 |
| 74 | Backend reset() method | n/a | the API of terminfo.dev's headless backends, not a sequence |
| 75 | DEC Special Graphics | pass | `core.charset.dec-graphics`, `core.charset.graphics-keeps-ascii` |
| 76 | UTF-8 mode | pass | `core.utf8.*` (ill-formed input becomes U+FFFD, WHATWG Encoding) |
| 77 | G0/G1 switching | pass | `core.charset.so-si`, `core.charset.g1-ascii-g0-graphics` |
| 78 | DEC line drawing | pass | `core.charset.line-drawing` |
| 79 | TERM env variable | pass | `src/features/holder/tests` `test_program_gets_terms_identity_not_another_terminals` (spawn environment, not reachable from a conformance Ctx); TERM=xterm-256color |
| 80 | Icon name (OSC 1) | pass | `core.osc1.icon-name`, `core.osc1.keeps-title`, `core.osc2.keeps-icon` |

Note on 24: DECRCTests and SCORCTests each fail `_Protection` (DECSCA, outside
the baseline). `_Reset` failed because DECSTR homed the cursor (73): the test
writes after DECSTR, then DECRC goes home and overwrites that write.

Note on 30 (and Modern 16): without DECLRMM, CPL and CNL stop at the scroll
margin in column 1. The esctest failures set DECLRMM and a left margin of 5.
Term then goes to the left margin, as its CR does and as xterm did before
patch #413. esctest's default (`--xterm-margin-opts` 0, xterm 413+
`marginOptions`) wants column 1. This is the same DECLRMM CR question as
Core 60, outside the baseline.

## Modern (69)

| # | Feature | Status | Evidence |
|---|---|---|---|
| 1 | Double underline (SGR 21) | pass | `sgr.21-double` |
| 2 | Curly underline (4:3) | pass | `sgr.4-3-curly` |
| 3 | Dotted underline (4:4) | pass | `sgr.4-4-dotted` |
| 4 | Dashed underline (4:5) | pass | `sgr.4-5-dashed` |
| 5 | Underline colour (SGR 58) | pass | `sgr.58-2`, `sgr.58-5`, `sgr.59` |
| 6 | Blink (SGR 5) | pass | `sgr.basic` |
| 7 | Overline (SGR 53) | pass | `sgr.53-overline`, `sgr.53-in-reset`, `sgr.53-reaches-viewer` |
| 8 | Bright fg (90-97) | pass | `sgr.bright` |
| 9 | Bright bg (100-107) | pass | `sgr.bright` |
| 10 | 256-colour fg (38;5) | pass | `sgr.38-5` |
| 11 | 256-colour bg (48;5) | pass | `sgr.48-5`, `sgr.48-5-colon` |
| 12 | 24-bit fg (38;2) | pass | `sgr.38-2-semicolon`, `sgr.38-2-colon` |
| 13 | 24-bit bg (48;2) | pass | `sgr.48-2` |
| 14 | DECSCUSR | pass | `decscusr.shapes` |
| 15 | CHA | pass | esctest CHATests 6/6 |
| 16 | CNL | pass | `cnl.stops-at-bottom-margin`, `cnl.below-region-to-last-line`; esctest CNLTests 3/5: the 2 failures set DECLRMM, as Core 30 |
| 17 | DSR 6 (CPR) | pass | every esctest position test reads the cursor through CPR |
| 18 | CSI s | pass | `scosc.same-as-decsc`; esctest SCORCTests 9/10, as Core 24 |
| 19 | CSI u | pass | as 18 |
| 20 | ICH | pass | esctest ICHTests 6/6 |
| 21 | DCH | pass | esctest DCHTests 6/6 |
| 22 | IL | pass | esctest ILTests 6/6 |
| 23 | DL | pass | esctest DLTests 10/10 |
| 24 | REP | pass | esctest REPTests 4/4 |
| 25 | modifyOtherKeys | pass | `mok.*` (levels 1 and 2, `CSI 27 ; mod ; code ~`, off and reset) |
| 26 | CSI u key encoding | pass | `kkp.*` 86/86 (keypad: `kkp.1.keypad`, `kkp.1.keypad-text`, `kkp.8.keypad`, `kkp.10.keypad-release`) |
| 27 | X10 mouse (?9) | pass | `mouse.9.*` |
| 28 | Button-event mouse (1002) | pass | `mouse.1002.drag` |
| 29 | Bracketed paste (2004) | pass | `paste.2004.*` |
| 30 | Synchronized output (2026) | pass | `2026.*` |
| 31 | Mouse tracking (1000) | pass | `mouse.1000.*` |
| 32 | SGR mouse (1006) | pass | `mouse.1006.*` |
| 33 | All-motion mouse (1003) | pass | `mouse.1003.hover` |
| 34 | Focus tracking (1004) | pass | `focus.1004.in-out`, `focus.off` |
| 35 | DECOM | pass | esctest DECSET_DECOM_Tests 3/3 |
| 36 | IRM | pass | `irm.*` (insert, cut at the right edge and margin, wide characters, DECSTR/RIS, repaint), `decrqm.irm`; esctest SM_IRM, SM_IRM_TruncatesAtRightMargin, RM_IRM, DECRQM_ANSI_IRM |
| 37 | DECCKM | pass | `xterm.decckm-up` |
| 38 | DECKPAM | pass | `deckpam.digits`, `deckpam.operators`, `deckpnm.numeric`, `deckpnm.esc-gt`, `deckpam.decstr-resets`, `deckpam.reaches-viewer` (ctlseqs VT220 keypad table; keys named as `termctl send --key Numpad1` names them) |
| 39 | Alt screen legacy (?47) | pass | `47.switch`, `47.keeps-cursor` |
| 40 | ?1047 | pass | `1047.alt` |
| 41 | ?1048 | pass | `1048.*` |
| 42 | Alt-scroll (?1007) | pass | `1007.*`; set at power-on (as Ghostty; xterm defaults it off) |
| 43 | Viewport holds on output | pass | `viewport.holds-on-output`, `viewport.bottom-follows` (a viewer session fed state-sync frames; xterm scrollTtyOutput false) |
| 44 | Window title (OSC 2) | pass | `osc2.title` |
| 45 | Icon and title (OSC 0) | pass | `core.osc0.icon-and-title` |
| 46 | OSC 52 | pass | `osc52.*`; esctest ManipulateSelectionDataTests 1/1 |
| 47 | OSC 10 query | pass | `osc10.query`, `osc10.default-is-theme-default`, `osc10.default-is-theme` (unset: the theme the viewer draws, told by `V_THEME`), `osc10.query-after-set`, `osc10.bel-after-set`; `osc10.reaches-viewer` (a set foreground draws the cells left in the default foreground) |
| 48 | OSC 11 query | pass | `osc11.*` (`osc11.default-is-theme`: unset, the background the viewer draws), `osc111.back-to-theme`, `osc11.reaches-viewer` |
| 49 | OSC 7 | pass | `osc7.*` |
| 50 | 24-bit truecolor | pass | as 12 and 13 |
| 51 | DECALN (ESC # 8) | pass | `decaln.fills`, `decaln.home`, `decaln.resets-margins`, `esc-hash.line-size-consumed`, `esc.intermediate-consumed`; esctest DECALNTests 3/3 |
| 52 | DA1 | pass | `da1.form` (esctest DATests expect xterm's own attribute list) |
| 53 | DSR 5 | pass | `dsr.5` |
| 54 | DA2 | pass | `da2.form` (esctest DA2Tests expect xterm's id) |
| 55 | DECRPM | pass | `decrqm.*`, `2026.decrqm`, `1048.decrqm`; esctest DECRQMTests 24/52 fail on modes Term lacks |
| 56 | CSI 18 t | pass | `xtwinops.18` (esctest has no text-area test in this revision) |
| 57 | COLORTERM env | pass | `src/features/holder/tests` `test_program_gets_terms_identity_not_another_terminals` (spawn environment, not reachable from a conformance Ctx) |
| 58 | TERM_PROGRAM env | pass | `src/features/holder/tests` `test_program_gets_terms_identity_not_another_terminals` (spawn environment, not reachable from a conformance Ctx) |
| 59 | VTE_VERSION env | n/a | only VTE terminals set it; Term setting it would claim to be VTE |
| 60 | NO_COLOR env | n/a | a user preference; a terminal must not set it |
| 61 | Mode 2031 colour scheme | pass | `2031.*` (colours suite: CSI ? 996 n from the theme background, DECRQM, reports on a theme change only while subscribed, RIS unsubscribes) |
| 62 | OSC 52 clipboard write | pass | `osc52.write` |
| 63 | OSC 4 palette | pass | `osc4.*` (query, set, pairs, cube and grey ramp, the theme's base colours, stop on error, RIS resets, `osc4.reaches-viewer`); esctest ChangeColorTests RGB/Hash*/Multiple |
| 64 | OSC 12 cursor colour | pass | `osc12.query`, `osc12.default-is-theme`, `osc12.query-after-set`, `osc12.sharp-form`, `osc12.reaches-viewer` (the viewer draws the set colour) |
| 65 | OSC 104 | pass | `osc104.*` (one, several, all entries; keeps OSC 10/11/12; `osc104.reaches-viewer`); esctest ResetColorTests 2/2 |
| 66 | OSC 110 | pass | `osc110.reset`, `osc110.undoes-set`, `osc110.only-fg`, `osc110.keeps-cursor`, `osc110.reaches-viewer` |
| 67 | OSC 111 | pass | `osc111.reset`, `osc111.query-after-reset` |
| 68 | OSC 112 | pass | `osc112.reset`, `osc112.undoes-set`, `osc112.only-cursor`, `osc110.reaches-viewer` |
| 69 | System clipboard paste | n/a | a viewer action (Cmd+V), already pinned by `paste.2004.*` for its bytes |

## Unicode (8)

| # | Feature | Status | Evidence |
|---|---|---|---|
| 1 | Emoji wide chars (2 cols) | pass | `width.emoji` |
| 2 | Emoji ZWJ sequences (2 cols) | pass | `width.zwj-sequence` |
| 3 | Regional indicator flags (2 cols) | pass | `width.flag`, `width.flag-then-flag` |
| 4 | VS16 emoji presentation | pass | `width.vs16`, `width.text-default` |
| 5 | Combining characters (0 cols) | pass | `width.combining`, `width.combining-stack` |
| 6 | East Asian Ambiguous Width | pass | `width.ambiguous-narrow` (narrow, as xterm and most terminals outside a CJK locale) |
| 7 | Grapheme cluster cursor movement | pass | `2027.grapheme-mode`, `2027.reset-keeps-set`: DECRQM ?2027 answers 3, permanently set |
| 8 | Wide char at line wrap | pass | `wrap.wide-at-last-column`, `wrap.wide-fits-last-two` |

Note on 1–5 and 7: Term always segments text into grapheme clusters (UAX #29)
and gives each cluster one width, which is what terminal-unicode-core specifies
for mode 2027 set; there is no legacy wcwidth mode. The cases assert that spec,
and DECRQM ?2027 reports the mode as permanently set (ctlseqs DECRPM Pm 3), so
DECSET/DECRST ?2027 change nothing.

## Rich (96): mapped, not a target yet

terminfo.dev's next tier, https://terminfo-dev.pages.dev/baseline/rich (read
2026-12-08). No terminal it tests reaches 100% (iTerm2 79, kitty 75, Ghostty
72). This map shows where Term stands; whether Rich, or which part of it,
becomes a target is still open. Same status words as above; the Summary
table above covers only the committed tiers.

Targets taken from Rich (decided 2026-12-08), because fish, Neovim, Helix and
agent TUIs use them directly: XTGETTCAP and DECRQSS (35, 36, done), the kitty
keyboard protocol and its flags (14, 65-69), and shell integration (19-31,
95: OSC 133 incl. `;B`, `;P` and `click_events`, OSC 633; done but for the GUI
side of 95). The other rows stay a map.

| pass | gap | none | n/a | total |
|---|---|---|---|---|
| 40 | 14 | 38 | 4 | 96 |

| # | Feature | Status | Evidence |
|---|---|---|---|
| 1 | Underline colour, indexed (SGR 58;5) | pass | `sgr.58-5` |
| 2 | Underline colour, truecolor (SGR 58;2) | pass | `sgr.58-2` |
| 3 | Reset underline colour (SGR 59) | pass | `sgr.59` |
| 4 | Reverse wrap (mode 45) | gap | esctest DECSET_RevWrap_Tests 2/5 (ReverseWraparound_BS, ..._LastCol_BS, ..._Multi fail) |
| 5 | Selective erase (DECSED) | gap | esctest DECSEDTests 9/18: every `_Protection` / `DECSCA` test fails (DECSCA is not implemented) |
| 6 | SL shift left (CSI Ps SP @) | none |  |
| 7 | SR shift right (CSI Ps SP A) | none |  |
| 8 | DECIC insert columns | gap | esctest DECICTests 1/7 |
| 9 | DECDC delete columns | gap | esctest DECDCTests 1/7 |
| 10 | Pixel mouse (1016) | pass | `mouse.1016.pixels` |
| 11 | urxvt mouse (1015) | pass | `mouse.1015.*`, `mouse.formats-*`, `mouse.1005-1015.decrqm` |
| 12 | DECLRMM (mode 69) | gap | esctest DECSET_DECLRMM_Tests 4/5; margins also fail CR/BS/NEL/CBT esctests (Core notes) |
| 13 | UTF-8 mouse (?1005) | pass | `mouse.1005.*` (UTF-8 from 95, NUL past 2015), `mouse.1000.past-limit` |
| 14 | Kitty keyboard protocol | pass | `kkp.*` 86/86: push/pop/query/set-modes, `kkp.push-full-evicts-oldest`, `kkp.screens-separate`; flags in rows 65-69 |
| 15 | Kitty graphics protocol | pass | `kgp.*` 141/143; sub-rows below carry the gaps |
| 16 | Sixel graphics | pass | `sixel.*` 29/30: `sixel.decsdm-80*` (?80), `sixel.1070*` (private/shared registers); the gap `p2-default-fills` is by decision |
| 17 | Hyperlinks (OSC 8) | pass | `osc8.*` |
| 18 | Text reflow on resize | none | reflow has unit tests (`prompt_resize_test.odin`), no conformance case |
| 19 | Semantic prompts (OSC 133) | pass | `shell_integration_test.odin` 36/36: `osc133.*` (A/N/P/B/I/C/D/L, k=, redraw=0, err=, cmdline, cmdline_url); `vt_osc_test.odin` `osc133.*` |
| 20 | VS Code shell integration (OSC 633) | pass | `osc633.*` (A-D, E with nonce, P;Cwd, unknown properties); F/G/H/I and the Env* properties are ignored |
| 21 | OSC 133;A prompt start | pass | `osc133.A.prompt-mode`, `osc133.A.fresh-line`, `osc133.A.unknown-options`, `osc133.N.prompt` |
| 22 | OSC 133;B command start | pass | `osc133.B.input`, `osc133.B.options`, `osc133.I.input` |
| 23 | OSC 133;C command executed | pass | `osc133.C.output`, `osc133.C.cmdline_url`, `osc133.C.cmdline` |
| 24 | OSC 133;D command finished | pass | `osc133.D.exit-code`, `osc133.D.no-code`, `osc133.D.cancelled`, `osc133.D.without-A`, `osc133.D.err-*` |
| 25 | OSC 133;P properties | pass | `osc133.P.prompt`, `osc133.P.continuation`, `osc133.A.k-s` |
| 26 | OSC 633;A | pass | `osc633.A` |
| 27 | OSC 633;B | pass | `osc633.B` |
| 28 | OSC 633;C | pass | `osc633.C` |
| 29 | OSC 633;D | pass | `osc633.D.exit`, `osc633.D.no-code` |
| 30 | OSC 633;E | pass | `osc633.E.commandline`, `osc633.E.nonce` (the nonce is not checked: Term sets no `VSCODE_NONCE`, the line is only shown) |
| 31 | OSC 633;P | pass | `osc633.P.cwd`, `osc633.P.unknown`, `osc633.P.is-property` |
| 32 | Notifications (OSC 9/777) | pass | `osc9.notify`, `osc777.notify` |
| 33 | iTerm2 inline images (OSC 1337 File) | gap | `osc1337.file` |
| 34 | DA3 | none |  |
| 35 | DECRQSS | pass | `decrqss.*` 13/13 (SGR, DECSCUSR, DECSTBM, DECSLRM; others answer `0$r`) |
| 36 | XTGETTCAP | pass | `xtgettcap.*` 27/27 (`device_query_test.odin`) |
| 37 | XTVERSION | pass | `xtversion.form`, `xtversion.real-version` |
| 38 | TERM_FEATURES | none | iTerm2's feature-reporting env/sequence |
| 39 | CSI 14 t window size in pixels | none | implemented (`parser/csi.odin` XTWINOPS 14), no case |
| 40 | CSI 16 t cell size in pixels | none | implemented (XTWINOPS 16), no case |
| 41 | CSI 20 t icon label | none | not handled |
| 42 | CSI 21 t window title | none | not handled |
| 43 | CSI 22;0 t push title | none | not handled |
| 44 | CSI 23;0 t pop title | none | not handled |
| 45 | XTREPORTCOLORS (CSI # R) | none |  |
| 46 | XTGETXRES (DCS + Q) | none |  |
| 47 | LC_TERMINAL env | n/a | iTerm2 sets it to name itself; Term setting it would claim to be iTerm2 |
| 48 | KITTY_* env | n/a | kitty's own variables |
| 49 | WEZTERM_* env | n/a | WezTerm's own variables |
| 50 | WT_SESSION env | n/a | Windows Terminal's own variable |
| 51 | iTerm2 cell size (OSC 1337) | none |  |
| 52 | iTerm2 capabilities (OSC 1337) | none |  |
| 53 | Sixel in DA1 | pass | `da1.sixel` |
| 54 | Sixel geometry report (XTSMGRAPHICS) | pass | `sixel.xtsmgraphics*` (registers, geometry, errors, not SU) |
| 55 | OSC 9;4 progress | pass | `osc9-4.*` (states 0-4, value, the cases ConEmu leaves open); the state reaches a viewer in HINTS (`test_progress_reaches_the_viewer`) |
| 56 | OSC 66 text sizing | gap | `osc66.text-size` |
| 57 | OSC 5522 clipboard | none |  |
| 58 | XTPUSHSGR (CSI # {) | none |  |
| 59 | XTPOPSGR (CSI # }) | none |  |
| 60 | XTSAVE (CSI ? Pm s) | gap | esctest XtermSaveTests 0/2 |
| 61 | XTRESTORE (CSI ? Pm r) | gap | esctest XtermSaveTests 0/2 |
| 62 | XTPUSHCOLORS (CSI # P) | none |  |
| 63 | XTPOPCOLORS (CSI # Q) | none |  |
| 64 | modifyOtherKeys mode 3 | none | levels 0-2 are cased (`baseline_modern_test.odin`) |
| 65 | Kitty keyboard flag 1 | pass | `kkp.1.*` incl. `kkp.1.ctrl-delete`, `kkp.1.alt-delete`, `kkp.1.alt-shift-delete`, `kkp.1.super-*-default` (default `kitty_super_keys=false`), `kkp.1.super-*` (opt-in `kitty_super_keys=true`), `kkp.1.no-text-keys`, `kkp.1.lock-bits-no-text`, `kkp.1.lock-text-stays-text`, `kkp.0.lock-bits-ignored`, `kkp.0.*-legacy` |
| 66 | Kitty keyboard flag 2 | pass | `kkp.2.*` incl. `kkp.2.release-ctrl-delete`, `kkp.2.release-alt-delete`, `kkp.2.release-alt-shift-delete`, `kkp.2.release-super-*-default`, `kkp.2.release-super-*` |
| 67 | Kitty keyboard flag 4 | pass | `kkp.4.shifted`, `kkp.4.no-shift`, `kkp.4.layout-shifted`, `kkp.4.base-layout`, `kkp.4.text-stays-text`, `kkp.28.all` |
| 68 | Kitty keyboard flag 8 | pass | `kkp.8.*` incl. `kkp.8.modifier-keys`, `kkp.10.modifier-release`, `kkp.3.modifier-keys-silent`, `kkp.8.lock-bits`; `kkp.F13-F35`, `kkp.media` |
| 69 | Kitty keyboard flag 16 | pass | `kkp.16.text`, `kkp.16.shifted-text`, `kkp.16.keypad-text`, `kkp.16.no-control-text`, `kkp.16.layout-text` |
| 70 | Kitty graphics: transmit | gap | `kgp.t.indexed-redraw` |
| 71 | Kitty graphics: display | gap | `kgp.p.relative-virtual-parent` (`kgp.p.cell-offset*` and non-virtual `kgp.p.relative*` pass) |
| 72 | Kitty graphics: animation | pass | `kgp.f.*`, `kgp.a.*`, `kgp.c.*`, `kgp.d.f-*`, `kgp.a=q.feature-e-animation` |
| 73 | Kitty graphics: Unicode placeholders | pass | `kgp.U.virtual` |
| 74 | OSC 52 clipboard read | gap | `osc52.read-refused`: Term refuses reads; whether to allow them (with consent) is a product decision |
| 75 | Special colour (OSC 5) | none | see `docs/BUG_BACKLOG.md` F5 |
| 76 | Reset highlight bg (OSC 117) | none |  |
| 77 | Reset highlight fg (OSC 119) | none |  |
| 78 | Highlight bg (OSC 17) | none |  |
| 79 | Highlight fg (OSC 19) | none |  |
| 80 | Pointer shape (OSC 22) | pass | `osc22.pointer` |
| 81 | Notifications (OSC 99) | gap | `osc99.notify` |
| 82 | Notifications (OSC 777) | pass | `osc777.notify` |
| 83 | VTE termprop (OSC 666) | none |  |
| 84 | Systemd context (OSC 3008) | none |  |
| 85 | Reset pointer fg (OSC 113) | none |  |
| 86 | Reset pointer bg (OSC 114) | none |  |
| 87 | Kitty colour protocol (OSC 21) | none |  |
| 88 | Kitty colour stack push (OSC 30001) | none |  |
| 89 | Kitty colour stack pop (OSC 30101) | none |  |
| 90 | Wayland app-id (OSC 176) | none |  |
| 91 | Screen flash (OSC 555) | none |  |
| 92 | Font size (OSC 7770) | none |  |
| 93 | Font + window size (OSC 7777) | none |  |
| 94 | Font ligatures | none | implemented (BUG_BACKLOG baseline B10), no conformance case |
| 95 | Kitty click events (OSC 133 `click_events`) | gap | `osc133.A.click-events*` pass: the core sends a prompt click as `CSI < 0;x;y M` and `termctl mouse click` reaches it; the GUI does not send a plain click there yet (a product decision: it competes with selection and double-click) |
| 96 | DSR ?996 colour scheme query | pass | `2031.theme-query`, `2031.*` |

## Out of the baseline

These esctest failures are not baseline gaps: reverse wrap (45/1045), DECLRMM
margins in CR/BS/NEL/CBT/CPL/CNL, ISO and DEC protection (SPA/EPA, DECSCA), DECCOLM,
rectangle operations, XTWINOPS window manipulation, title modes, colour
changes through esctest's xterm-only queries, and the SGR classes, which read
attributes through XTREPORTSGR (xterm only).

## Decisions

- OSC 1337 `ScrollSpeed=` is not read (decided 2026-12-23): iTerm2's escape
  code page (https://iterm2.com/documentation-escape-codes.html, read
  2026-12-23) lists 39 OSC 1337 keys and none sets the wheel speed. Term had
  made up the key, and with state sync the GUI never saw it. iTerm2's source
  was not checked. The wheel speed comes from `scroll_speed` in the config or
  `--scroll-speed`. Case `osc1337.file`.
- OSC 9;4 where ConEmu (AnsiEscapeCodes.html) and Windows Terminal
  (progress-bar-sequences, 2025-08-21) say nothing (decided 2026-12-10): an
  unknown or missing st changes nothing; an omitted or non-numeric pr keeps
  the value (ConEmu: *"pr is optional"* for 2 and 4); pr over 100 is held at
  100; st 3 keeps the value it ignores; RIS removes progress. Cases
  `osc9-4.*`.
- Mouse coordinates follow xterm 413 `button.c` byte for byte (decided
  2026-12-09): in the X10 and ?1005 forms a position past the limit (223,
  2015) is sent as NUL, xterm's *"past-end marker"*, where Term used to send
  0xFF; the coordinate modes ?1005/?1006/?1015/?1016 are exclusive and a reset
  only ends its own (`charproc.c`). Cases `mouse.1000.past-limit`,
  `mouse.formats-*`.
- Sixel DECSDM (?80) follows xterm (decided 2026-12-09): set means *no*
  sixel scrolling, the image at the top-left and the cursor unmoved (xterm 413
  `ptyx.h:3823` `SixelScrolling(xw) (!((xw)->keyboard.flags & MODE_DECSDM))`,
  `graphics_sixel.c` `init_sixel_background`). The VT330/VT340 manual (2nd ed.)
  says the opposite and the VT382 manuals agree with xterm (ctlseqs "Technical
  manuals"); programs that use ?80 target xterm. Cases `sixel.decsdm-80*`.
- XTSMGRAPHICS answers what Term's decoder has (decided 2026-12-09): 256 colour
  registers that cannot be resized, so `Pa=3` answers failure (Ps 3), and a
  maximum geometry of 4096×4096, the largest square `KITTY_MAX_PIXELS` allows.
  ctlseqs allows either: implementations *"configured for graphics should
  report zeroes for the maximum geometry rather than a failure"* only when they
  have no maximum. Cases `sixel.xtsmgraphics*`.
- RIS keeps the colours OSC 10/11/12 set (decided 2026-12-08): xterm's
  `ReallyReset` resets only the ANSI palette, and only OSC 110-119 reset the
  dynamic colours (xterm 414 `charproc.c`, `misc.c`). kitty clears them on
  reset; the specs require neither, so there is no case.
- A colon sub-parameter on an SGR code that defines none is ignored and the
  code still applies (decided 2026-12-08): ECMA-48 5th ed. 5.4.2 b)/c) make
  `1:2` one parameter sub-string, and xterm ctlseqs (Patch #413) defines
  colon sub-parameters only for 38/48. Term reads them for 4 (`4:n`) and
  38/48/58; cases `sgr.subparam-*`. VTE (`sgr.hh`), foot (`csi.c`) and kitty
  (`cursor.c`) also apply the code; Ghostty skips it as unknown.
- `4:n` with a style Term does not know (`4:9`) is a single underline
  (decided 2026-12-08): neither ECMA-48 nor xterm defines `4:n`, and
  implementations disagree (VTE skips it, foot turns the underline off, kitty
  clamps to 5, Ghostty uses single). Term keeps what it did; there is no case.
- Cmd+Left/Right/Delete/Backspace under Kitty keyboard flags keep Term's macOS
  line-editing shortcuts (`^A` / `^E` / `^U`, release silent) by default, with
  `kitty_super_keys: true` in `config.json5` opting in to Kitty protocol bytes
  (`CSI 1;9D`, `CSI 1;9C`, `CSI 3;9~`, `CSI 127;9u`; decided 2026-12-09): fish
  requests the Kitty keyboard protocol since 4.0.0 and binds `alt-delete` and
  `ctrl-delete`, but has no default `super-*` bindings, so forwarding
  `CSI 1;9D` / `3;9~` / `127;9u` by default breaks Cmd line editing in fish.
  Ghostty takes the same macOS default (`src/config/Config.zig`: *"Natural text
  editing" keybinds. This forces these keys to go back to legacy encoding (not
  fixterms). It seems macOS users more than others are used to these keys so we
  set them as defaults*); kitty has no default `cmd+left/right/backspace`
  bindings and uses `map ... send_text <modes>` (`normal`, `application`,
  `kitty`, `all`). `Alt+Delete` and `Ctrl+Delete` always follow the Kitty
  protocol under any kitty flag; legacy mode (`flags == 0`) is unchanged.
- Kitty graphics `d=f` / `d=F` frame deletion (decided 2026-12-09): the protocol
  doc only says *"Delete animation frames"* without specifying which frame or
  when the image itself is freed. Term follows kitty `kitty/graphics.c:2287-2339,3056-3064`
  (commit `d8b932e2`): `r` selects the 1-based frame (`r=0` -> frame 1, `r > count`
  clamps to the last frame); when only the root frame remains, `d=f` is a no-op
  and `d=F` deletes the image and its placements.
- Kitty graphics animation replies (`a=a`, `a=f`; decided 2026-12-09): the
  protocol doc does not specify `a=a` / `a=f` reply formatting; Term follows
  kitty commit `d8b932e2` (`kitty/graphics.h:34`, `kitty/graphics.c:1164-1169,2088-2092,3170-3199`,
  `kitty_tests/graphics.py:2052-2060,2309-2330`): `a=a` sends no reply on
  success (whatever `q` is) and replies `ENOENT` (with `,r=<r>` if `r` was
  given) when the image is missing; `a=f` resolves the 1-based frame number
  (`r=0` or `r > count+1` -> `count+1`) before decoding and includes `,r=<frame>`
  after `i`/`I`/`p` on both `OK` and post-resolution error replies (while
  missing-image `ENOENT` and indexed `EINVAL` carry only the client's own
  nonzero `r`).
- Kitty graphics delete replies (`a=d`; decided 2026-12-09): the protocol doc
  does not say whether a delete replies. Term follows kitty commit `d8b932e2`
  (`kitty/graphics.c:3120,3214`; `kitty_tests/graphics.py:1983`): `a=d` never
  replies, whatever `q` is, except the `EINVAL` for both `i` and `I` that every
  command gets (`graphics.c:3124-3127`).
- Kitty graphics loading mode and gapless frames (decided 2026-12-09): with
  `s=2`, kitty's skip loop moves `current_frame_index` across gapless frames
  before it stops at the wrap, without showing them (`graphics.c:2405-2411`,
  `d8b932e2`), and then finds that frame due on every scan. Term does not move
  at all while no timed frame follows the current one, so the frame index stays
  on a frame that is shown and nothing wakes until a new frame arrives.
