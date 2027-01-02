#include "yk_toolbar.h"
#include "yk_appearance.h"

#include <assert.h>

int main(void) {
    assert(!yk_classic_available(0));
    assert(!yk_classic_available(4));
    assert(yk_classic_available(5));
    assert(yk_classic_available(6));
    assert(yk_classic_available(7));
    assert(yk_classic_available(8));
    assert(yk_classic_available(15));
    assert(yk_classic_available(26));
    for (int classic = 0; classic <= 1; ++classic) {
        assert(yk_theme_allowed(classic, YKThemeLight));
        assert(yk_theme_allowed(classic, YKThemeDark));
        assert(yk_theme_allowed(classic, YKThemeBlack) == !classic);
        assert(!yk_theme_allowed(classic, -1));
        assert(yk_theme_allowed(classic, YKThemeSystem) == !classic);
    }

    for (int wide = 0; wide <= 1; ++wide) {
        assert(yk_home_buttons(1, wide, 1, 0));
        assert(!yk_home_buttons(1, wide, 1, 1));
        assert(!yk_home_buttons(1, wide, 0, 0));
        assert(yk_home_buttons(0, wide, 1, 0) == !wide);
    }
    assert(!yk_wide_toolbar(0, 932));
    assert(!yk_wide_toolbar(1, 699));
    assert(yk_wide_toolbar(1, 700));
    assert(yk_home_top(0, 900, 68) == 54);
    assert(yk_home_top(0, 1200, 68) == 62);
    assert(yk_home_top(1, 650, 55) == 130);
    assert(yk_home_top(1, 300, 48) == 12);
    assert(yk_strip_tab_width(712, 0) == 0);
    assert(yk_strip_tab_width(712, 1) == 232);
    assert(yk_strip_tab_width(712, 4) == 169.5);
    assert(yk_strip_tab_width(968, 12) == 132);
    assert(yk_grid_columns(320) == 2);
    assert(yk_grid_columns(700) == 3);
    assert(yk_grid_columns(768) == 4);
    assert(yk_grid_columns(1024) == 5);
    assert(yk_grid_columns(1366) == 5);

    assert(yk_zoom_percent(-10, 308) == 50);
    assert(yk_zoom_percent(104, 308) == 100);
    assert(yk_zoom_percent(109, 308) == 105);
    assert(yk_zoom_percent(304, 308) == 200);
    assert(yk_zoom_percent(500, 308) == 200);
    assert(yk_zoom_percent(0, 0) == 100);
    assert(yk_overlay_position(-1, 120) == 0);
    assert(yk_overlay_position(0.25, 120) == 30);
    assert(yk_overlay_position(1.5, 120) == 120);
    assert(yk_overlay_position(0.5, -10) == 0);

    assert(yk_edge_progress(320, -1) == 0);
    assert(yk_edge_progress(320, 48) == 0.5);
    assert(yk_edge_progress(320, 96) == 1);
    assert(yk_edge_progress(768, 120) == 1);
    assert(yk_edge_progress(768, 400) == 1);

    assert(yk_site_icon_target(1) == 40);
    assert(yk_site_icon_target(2) == 80);
    assert(yk_site_icon_target(3) == 120);
    assert(yk_site_icon_target(4) == 120);
    assert(!yk_site_icon_fits(32, 32, 32));
    assert(!yk_site_icon_fits(16, 16, 120));
    assert(yk_site_icon_fits(120, 120, 16));
    assert(!yk_site_icon_fits(15, 15, 0));
    assert(yk_site_icon_fits(16, 16, 0));
    assert(!yk_site_icon_fits(32, 16, 0));
    assert(!yk_site_icon_fits(64, 64, 96));
    assert(yk_site_icon_fits(128, 128, 96));
    assert(!yk_site_icon_fits(129, 129, 0));

    const int widths[] = {304, 344, 359, 364, 374, 414, 700, 1008};
    for (unsigned i = 0; i < sizeof(widths) / sizeof(widths[0]); ++i) {
        int width = widths[i];
        int slot = yk_toolbar_slot(width);
        assert(width - 4 * slot - 8 >= 120);
        assert(slot >= 44);
    }

    assert(yk_search_progress(0, 0) == 0);
    assert(yk_search_progress(80, 0) == 0);
    assert(yk_search_progress(-10, 90) == 0);
    assert(yk_search_progress(74, 90) == 0);
    assert(yk_search_progress(106, 90) == 0.5);
    assert(yk_search_progress(138, 90) == 1);
    assert(yk_search_progress(300, 90) == 1);

    assert(!yk_tab_count_overflows(9));
    assert(yk_tab_count_overflows(10));
    assert(yk_tab_count_overflows(64));

    assert(yk_menu_height(740, 800, 712) == 740);
    assert(yk_menu_height(740, 740, 712) == 740);
    assert(yk_menu_height(740, 480, 448) == 448);
    assert(yk_menu_height(740, 80, 0) == 80);

    double travel = 0;
    assert(!yk_toolbar_hidden(0, 32, 32, &travel));
    assert(!yk_toolbar_hidden(0, 32, 0, &travel));
    assert(yk_toolbar_hidden(0, 33, 1, &travel));
    assert(yk_toolbar_hidden(1, 200, 167, &travel));
    assert(yk_toolbar_hidden(1, 184, -16, &travel));
    assert(!yk_toolbar_hidden(1, 183, -1, &travel));
    assert(!yk_toolbar_hidden(1, 0, -1, &travel));
    assert(travel == 0);
    return 0;
}
