# interface

## launch

the launch image and splash share the orange background. the sticker grows
from half size and the [name](text.md) rises 14 points after an 80 ms delay.
the layer animations reach the render server before content starts. the
splash waits only for the remaining entrance time before fading out.
reduced motion skips the entrance and fade.

## start page and tabs

the tab grid separates regular tabs, anonymous tabs and local groups.
search matches page titles and addresses. swipe a card left or right to close it.
hold and drag to reorder the unfiltered list. use the grid menu to select
regular tabs and confirm with the checkmark. group membership is saved with
the tabs in the same sqlite transaction.

the start page shows saved sites and frequent hosts in a horizontal strip.
hold a shortcut to hide it or drag it to reorder the strip. the plus opens a dialog for the site address and an optional name.
scrolling moves search into the top bar. AI Mode opens Google Search with udm=50.
site icons come from the page's own host through Chromium. the memory cache
holds up to 64 icons. a memory warning drops decoded [tab previews](tabs.md).

anonymous tabs share Chromium cookies and site data with regular tabs. Yoko
skips history writes, Recent tabs and session restore for anonymous tabs.
bookmarks saved by hand remain available.

the toolbar uses the browser theme around the status bar and the screen edges.
the tab button counts tabs in the current mode and shows `:D` from ten tabs.
swipe from the left edge to go back or from the right edge to go forward.
the button beside the address opens site information.

the menu is a scrollable card anchored above or below its button. it holds the commands for
the current page, the lists, ad blocking, the desktop version, settings and the two data
screens. checked rows show the current per-site choice.

## downloads

open downloads from the page menu. tap the circle to pause or resume a transfer.
the ring shows progress when the file size is known. tap the row to stop it.
tap a saved file to preview it or open it in another app. swipe to delete a file.
the badge counts active downloads. a banner shows the filename when a download starts.
completion and failure use a banner in the
foreground and a local notification in the background.

## lists and settings

history, bookmarks and recent tabs are grouped tables with a back arrow on the left and a clear action on the right
where it applies. rows open an address, or a closed tab as a new tab. swipe deletion removes
one entry.

settings search matches section names, labels and values. choices open a scrollable panel with the current value marked.
page zoom runs from 50% to 200% in steps of 5%. tap the percentage to reset it to 100%.

developer settings contains the debug overlay, JavaScript JIT, hardware graphics and the log.
JIT and hardware graphics changes take effect at the next start. the overlay shows display
callbacks per second, the longest frame interval, CPU use, thread count, resident and
virtual memory, physical RAM, incoming rate and total, GPU and JIT settings, tab count,
load progress and the current host. it includes the OS version, architecture and core count.
enabling the overlay also selects informational logging on the next launch. drag it to move it. the position is relative to the available space.

## theme and type

settings separates design from colour. modern is the default and offers light,
dark and black. classic is available on iOS 5 and later and offers light and
dark.
each design remembers its own colour. anonymous tabs use the dark theme.
bars, cards and fields use the palette's surface levels. the interface uses the system font and JetBrains Mono for monospaced text.
the toolbar glyphs come from the bundled artwork.
the search provider marks keep their colours.

## language

the interface follows the system by default. settings offers Russian, English,
Japanese and Simplified Chinese. `YKLanguage` stores the language tag or an empty string
for the system choice. pages keep the system language list in `Accept-Language`.
