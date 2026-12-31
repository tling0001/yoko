#ifndef YOKO_IOS_SHELL_YK_APPEARANCE_H
#define YOKO_IOS_SHELL_YK_APPEARANCE_H

typedef enum {
    YKThemeLight = 0,
    YKThemeDark = 1,
    YKThemeBlack = 2,
    YKThemeSystem = 3,
} YKThemeStyle;

static inline int yk_classic_available(long major) {
    return major >= 5 && major <= 7;
}

static inline int yk_theme_allowed(int classic, long value) {
    return value >= YKThemeLight && value <= (classic ? YKThemeDark : YKThemeSystem);
}

#endif
