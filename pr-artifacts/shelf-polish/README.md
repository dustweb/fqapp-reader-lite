# Shelf visual polish

## Controlled widget render comparisons

Captured at 390 × 844 dp with motion disabled. The same test shelf and view state are used in each pair.

### Category sheet — classic theme

| Before | After |
| --- | --- |
| ![Classic category sheet before](https://raw.githubusercontent.com/ch6vip/novel-sound/style/bookshelf-overlay-polish/pr-artifacts/shelf-polish/before/classic-categories.png) | ![Classic category sheet after](https://raw.githubusercontent.com/ch6vip/novel-sound/style/bookshelf-overlay-polish/pr-artifacts/shelf-polish/after/classic-categories.png) |

### Category sheet — archive theme

| Before | After |
| --- | --- |
| ![Archive category sheet before](https://raw.githubusercontent.com/ch6vip/novel-sound/style/bookshelf-overlay-polish/pr-artifacts/shelf-polish/before/archive-categories.png) | ![Archive category sheet after](https://raw.githubusercontent.com/ch6vip/novel-sound/style/bookshelf-overlay-polish/pr-artifacts/shelf-polish/after/archive-categories.png) |

### Layout menu — classic theme

| Before | After |
| --- | --- |
| ![Classic layout menu before](https://raw.githubusercontent.com/ch6vip/novel-sound/style/bookshelf-overlay-polish/pr-artifacts/shelf-polish/before/classic-layouts.png) | ![Classic layout menu after](https://raw.githubusercontent.com/ch6vip/novel-sound/style/bookshelf-overlay-polish/pr-artifacts/shelf-polish/after/classic-layouts.png) |

## Layout measurements

- The category sheet now sizes itself to its content instead of reserving 72% of the available sheet height. Its outer padding is 24/8/24/16 dp. The heading-to-options gap is 8 dp, down from 16 dp.
- Every category row is 48 dp high, with a fixed 20 dp leading icon/check slot and an 8 dp gap before the label. Consecutive filter rows have a 2 dp gap, down from 6 dp: the text remains in the same column and each row advances 50 dp instead of 62 dp.
- The create action uses the same 48 dp row, 20 dp icon slot and label column, with a plus icon and 16 dp divider between it and the author filter.
- The classic layout menu fixes the check, icon and label columns to 18 dp, 16 dp and measured text width. Their gaps are 8 dp and 10 dp. Each menu item is 44 dp high, down from the default 56 dp; vertical menu padding is 4 dp, down from the default 8 dp at each edge. Horizontal row padding is 12 dp per side. The menu width tracks the labels and columns instead of rounding up to the default 168 dp minimum.
- Category and empty-state components serve both shelf themes. The three-option layout popup exists in the classic theme; the archive theme keeps its existing layout settings sheet.
- The empty-shelf link says “查看已缓存” in both themes and keeps the existing tab-switch callback.

## Verification

- `flutter analyze --no-pub`
- `flutter test --no-pub test/shelf_overlay_visual_test.dart test/shelf_groups_sheet_test.dart test/library_cached_tab_test.dart test/shelf_visual_alignment_test.dart test/classic_shelf_ui_test.dart test/library_shelf_test.dart --reporter compact`
- Widget rendering and geometry assertions cover the shared category sheet in both themes, the classic layout menu, and the empty-link destination.

These are controlled Flutter widget renders. No physical-device validation is claimed.
