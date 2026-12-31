//
//  cheatpanel.m
//  lara — compact floating cheat panel rendered in SpringBoard via RemoteCall.
//

#import "cheatpanel.h"
#import "CYRemoteCompat.h"
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <math.h>
#import <string.h>
#import <stdio.h>

typedef struct {
    double x;
    double y;
    double width;
    double height;
} CP_Rect;

static uint64_t gCPWindow = 0;
static uint64_t gCPPanel = 0;
static uint64_t gCPStatusLabel = 0;
static uint64_t gCPInvButton = 0;
static uint64_t gCPProbeButton = 0;
static uint64_t gCPCloseButton = 0;
static uint64_t gCPStaminaButton = 0;
static uint64_t gCPDamageButton = 0;
static uint64_t gCPTeleportButton = 0;
static bool gCPInvincibleEnabled = false;
static bool gCPUnlimitedStaminaEnabled = false;
static bool gCPDamage2xEnabled = false;
static bool gCPTeleportEnabled = false;
static float gCPLastHealth = 0;
static float gCPLastMaxHealth = 0;
static float gCPLastStamina = 0;
static float gCPLastStaminaMax = 0;
static float gCPLastHealthDelta = 0;

static const double kCheatPanelWindowLevel = 999996.0;

static void cp_set_frame(uint64_t obj, CP_Rect r)
{
    if (!r_is_objc_ptr(obj)) return;
    r_msg2_main_raw(obj, "setFrame:", &r, sizeof(r), NULL, 0, NULL, 0, NULL, 0);
}

static void cp_send_double(uint64_t obj, const char *sel, double v)
{
    if (!r_is_objc_ptr(obj)) return;
    r_msg2_main_raw(obj, sel, &v, sizeof(v), NULL, 0, NULL, 0, NULL, 0);
}

static void cp_set_background_white(uint64_t view, double white, double alpha)
{
    if (!r_is_objc_ptr(view)) return;
    uint64_t UIColor = r_class("UIColor");
    if (!r_is_objc_ptr(UIColor) || !r_responds(UIColor, "colorWithWhite:alpha:")) return;
    uint64_t color = r_msg2_main_raw(UIColor, "colorWithWhite:alpha:",
                                     &white, sizeof(white),
                                     &alpha, sizeof(alpha),
                                     NULL, 0, NULL, 0);
    if (r_is_objc_ptr(color))
        r_msg2_main(view, "setBackgroundColor:", color, 0, 0, 0);
}

static void cp_set_text(uint64_t label, const char *text)
{
    if (!r_is_objc_ptr(label)) return;
    uint64_t str = r_nsstr_retained(text ? text : "");
    if (!r_is_objc_ptr(str)) return;
    r_msg2_main(label, "setText:", str, 0, 0, 0);
    r_msg2_main(str, "release", 0, 0, 0, 0);
}

static uint64_t cp_make_label(const char *text, double x, double y, double w, double h)
{
    uint64_t UILabel = r_class("UILabel");
    uint64_t alloc = r_is_objc_ptr(UILabel)
        ? r_msg2_main(UILabel, "alloc", 0, 0, 0, 0) : 0;
    uint64_t label = r_is_objc_ptr(alloc)
        ? r_msg2_main(alloc, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(label)) return 0;

    cp_set_frame(label, (CP_Rect){ x, y, w, h });
    r_msg2_main(label, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(label, "setClipsToBounds:", 1, 0, 0, 0);
    r_msg2_main(label, "setNumberOfLines:", 2, 0, 0, 0);
    cp_set_background_white(label, 0.0, 0.30);

    uint64_t layer = r_msg2_main(label, "layer", 0, 0, 0, 0);
    if (r_is_objc_ptr(layer)) {
        cp_send_double(layer, "setCornerRadius:", 7.0);
        r_msg2_main(layer, "setMasksToBounds:", 1, 0, 0, 0);
    }

    cp_set_text(label, text);

    uint64_t UIColor = r_class("UIColor");
    uint64_t white = r_is_objc_ptr(UIColor) && r_responds(UIColor, "whiteColor")
        ? r_msg2_main(UIColor, "whiteColor", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(white))
        r_msg2_main(label, "setTextColor:", white, 0, 0, 0);
    return label;
}

static uint64_t cp_make_button(const char *title, double x, double y, double w, double h)
{
    uint64_t UIButton = r_class("UIButton");
    uint64_t button = r_is_objc_ptr(UIButton)
        ? r_msg2_main(UIButton, "buttonWithType:", 1, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(button)) return 0;

    cp_set_frame(button, (CP_Rect){ x, y, w, h });
    r_msg2_main(button, "setClipsToBounds:", 1, 0, 0, 0);
    cp_set_background_white(button, 0.0, 0.58);

    uint64_t layer = r_msg2_main(button, "layer", 0, 0, 0, 0);
    if (r_is_objc_ptr(layer)) {
        cp_send_double(layer, "setCornerRadius:", 9.0);
        r_msg2_main(layer, "setMasksToBounds:", 1, 0, 0, 0);
    }

    uint64_t str = r_nsstr_retained(title ? title : "");
    if (r_is_objc_ptr(str)) {
        r_msg2_main(button, "setTitle:forState:", str, 0, 0, 0);
        r_msg2_main(str, "release", 0, 0, 0, 0);
    }
    uint64_t UIColor = r_class("UIColor");
    uint64_t white = r_is_objc_ptr(UIColor) && r_responds(UIColor, "whiteColor")
        ? r_msg2_main(UIColor, "whiteColor", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(white))
        r_msg2_main(button, "setTitleColor:forState:", white, 0, 0, 0);
    return button;
}

static uint64_t cp_make_invocation(uint64_t target, const char *selName,
                                   const void *arg, size_t argSize)
{
    if (!r_is_objc_ptr(target) || !selName) return 0;
    uint64_t sel = r_sel(selName);
    uint64_t sig = sel
        ? r_msg2_main(target, "methodSignatureForSelector:", sel, 0, 0, 0) : 0;
    uint64_t NSInvocation = r_class("NSInvocation");
    uint64_t inv = r_is_objc_ptr(NSInvocation) && r_is_objc_ptr(sig)
        ? r_msg2_main(NSInvocation, "invocationWithMethodSignature:", sig, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(inv)) return 0;

    r_msg2_main(inv, "setTarget:", target, 0, 0, 0);
    r_msg2_main(inv, "setSelector:", sel, 0, 0, 0);
    if (arg && argSize > 0) {
        uint64_t argBuf = r_dlsym_call(R_TIMEOUT, "malloc", argSize,
                                       0, 0, 0, 0, 0, 0, 0);
        if (argBuf) {
            remote_write(argBuf, arg, argSize);
            r_msg2_main(inv, "setArgument:atIndex:", argBuf, 2, 0, 0);
            r_free(argBuf);
        }
    }
    r_msg2_main(inv, "retainArguments", 0, 0, 0, 0);
    return inv;
}

static void cp_retain_action_target(uint64_t owner, uint64_t target)
{
    if (!r_is_objc_ptr(owner) || !r_is_objc_ptr(target)) return;
    uint64_t key = r_sel("cyanideCheatPanelActionTargets");
    if (!key) return;
    uint64_t arr = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                owner, key, 0, 0, 0, 0, 0, 0);
    if (!r_is_objc_ptr(arr)) {
        uint64_t NSMutableArray = r_class("NSMutableArray");
        arr = r_is_objc_ptr(NSMutableArray)
            ? r_msg2_main(NSMutableArray, "array", 0, 0, 0, 0) : 0;
        if (!r_is_objc_ptr(arr)) return;
        r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                     owner, key, arr, 1 /* RETAIN_NONATOMIC */, 0, 0, 0, 0);
    }
    r_msg2_main(arr, "addObject:", target, 0, 0, 0);
}

static void cp_wire_button_command(uint64_t button, uint64_t panel, int command)
{
    if (!r_is_objc_ptr(button) || !r_is_objc_ptr(panel)) return;
    int64_t value = (int64_t)command;
    uint64_t inv = cp_make_invocation(panel, "setTag:", &value, sizeof(value));
    uint64_t invokeSel = r_sel("invoke");
    if (!r_is_objc_ptr(inv) || !invokeSel) return;
    r_msg2_main(button, "addTarget:action:forControlEvents:",
                inv, invokeSel, 64 /* UIControlEventTouchUpInside */, 0);
    cp_retain_action_target(button, inv);
}

static uint64_t cp_window_scene_from_app(uint64_t app)
{
    if (!r_is_objc_ptr(app)) return 0;
    uint64_t keyWin = r_msg2_main(app, "keyWindow", 0, 0, 0, 0);
    if (!r_is_objc_ptr(keyWin)) {
        uint64_t windows = r_msg2_main(app, "windows", 0, 0, 0, 0);
        if (r_is_objc_ptr(windows)) {
            uint64_t cnt = r_msg2_main(windows, "count", 0, 0, 0, 0);
            if (cnt > 0 && cnt < 64)
                keyWin = r_msg2_main(windows, "objectAtIndex:", 0, 0, 0, 0);
        }
    }
    if (!r_is_objc_ptr(keyWin)) return 0;
    return r_msg2_main(keyWin, "windowScene", 0, 0, 0, 0);
}

bool cheatpanel_install_in_session(void)
{
    if (r_is_objc_ptr(gCPWindow)) {
        r_msg2_main(gCPWindow, "setHidden:", 0, 0, 0, 0);
        return true;
    }

    uint64_t UIApplication = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(UIApplication)
        ? r_msg2_main(UIApplication, "sharedApplication", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(app)) {
        printf("[CP] install: sharedApplication nil\n");
        return false;
    }
    uint64_t scene = cp_window_scene_from_app(app);
    if (!r_is_objc_ptr(scene)) {
        printf("[CP] install: no windowScene\n");
        return false;
    }

    CGRect bounds = UIScreen.mainScreen.bounds;
    double sw = isfinite(bounds.size.width) && bounds.size.width >= 200.0 ? bounds.size.width : 390.0;
    double sh = isfinite(bounds.size.height) && bounds.size.height >= 200.0 ? bounds.size.height : 844.0;

    double panelW = sw - 24.0;
    if (panelW > 268.0) panelW = 268.0;
    double panelH = 332.0;
    double panelX = 12.0;
    double panelY = 58.0;
    if (panelY + panelH > sh - 12.0) panelY = sh - panelH - 12.0;
    if (panelY < 12.0) panelY = 12.0;

    uint64_t UIWindow = r_class("UIWindow");
    uint64_t winAlloc = r_is_objc_ptr(UIWindow)
        ? r_msg2_main(UIWindow, "alloc", 0, 0, 0, 0) : 0;
    uint64_t win = r_is_objc_ptr(winAlloc)
        ? r_msg2_main(winAlloc, "initWithWindowScene:", scene, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(win)) {
        printf("[CP] install: UIWindow init failed\n");
        return false;
    }

    cp_set_frame(win, (CP_Rect){ panelX, panelY, panelW, panelH });
    cp_send_double(win, "setWindowLevel:", kCheatPanelWindowLevel);
    if (r_responds(win, "setOpaque:"))
        r_msg2_main(win, "setOpaque:", 0, 0, 0, 0);
    if (r_responds(win, "setClipsToBounds:"))
        r_msg2_main(win, "setClipsToBounds:", 1, 0, 0, 0);
    r_msg2_main(win, "setUserInteractionEnabled:", 1, 0, 0, 0);

    uint64_t UIView = r_class("UIView");
    uint64_t panelAlloc = r_is_objc_ptr(UIView)
        ? r_msg2_main(UIView, "alloc", 0, 0, 0, 0) : 0;
    uint64_t panel = r_is_objc_ptr(panelAlloc)
        ? r_msg2_main(panelAlloc, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(panel)) {
        printf("[CP] install: panel init failed\n");
        return false;
    }
    cp_set_frame(panel, (CP_Rect){ 0.0, 0.0, panelW, panelH });
    r_msg2_main(panel, "setUserInteractionEnabled:", 1, 0, 0, 0);
    r_msg2_main(panel, "setClipsToBounds:", 1, 0, 0, 0);
    cp_set_background_white(panel, 0.07, 0.94);
    uint64_t panelLayer = r_msg2_main(panel, "layer", 0, 0, 0, 0);
    if (r_is_objc_ptr(panelLayer)) {
        cp_send_double(panelLayer, "setCornerRadius:", 16.0);
        r_msg2_main(panelLayer, "setMasksToBounds:", 1, 0, 0, 0);
    }
    r_msg2_main(panel, "setTag:", 0, 0, 0, 0);
    r_msg2_main(win, "addSubview:", panel, 0, 0, 0);

    double innerX = 12.0;
    double innerW = panelW - 24.0;

    uint64_t title = cp_make_label("Cheat Panel", innerX, 8.0, innerW, 24.0);
    if (r_is_objc_ptr(title)) {
        cp_set_background_white(title, 0.0, 0.0);
        r_msg2_main(panel, "addSubview:", title, 0, 0, 0);
    }

    uint64_t status = cp_make_label("Target belum siap\nInvincible: OFF", innerX, 34.0, innerW, 44.0);
    if (r_is_objc_ptr(status))
        r_msg2_main(panel, "addSubview:", status, 0, 0, 0);

    uint64_t inv = cp_make_button("Invincible: OFF", innerX, 82.0, innerW, 36.0);
    if (r_is_objc_ptr(inv)) {
        cp_wire_button_command(inv, panel, kCheatPanelCmdInvincible);
        r_msg2_main(panel, "addSubview:", inv, 0, 0, 0);
    }

    uint64_t stamina = cp_make_button("Stamina: MAX", innerX, 122.0, innerW, 36.0);
    if (r_is_objc_ptr(stamina)) {
        cp_wire_button_command(stamina, panel, kCheatPanelCmdUnlimitedStamina);
        r_msg2_main(panel, "addSubview:", stamina, 0, 0, 0);
    }

    uint64_t damage = cp_make_button("Damage: 1x", innerX, 162.0, innerW, 36.0);
    if (r_is_objc_ptr(damage)) {
        cp_wire_button_command(damage, panel, kCheatPanelCmdDamage2x);
        r_msg2_main(panel, "addSubview:", damage, 0, 0, 0);
    }

    uint64_t teleport = cp_make_button("Teleport: OFF", innerX, 202.0, innerW, 36.0);
    if (r_is_objc_ptr(teleport)) {
        cp_wire_button_command(teleport, panel, kCheatPanelCmdTeleport);
        r_msg2_main(panel, "addSubview:", teleport, 0, 0, 0);
    }

    uint64_t probe = cp_make_button("Probe Player", innerX, 242.0, innerW, 34.0);
    if (r_is_objc_ptr(probe)) {
        cp_wire_button_command(probe, panel, kCheatPanelCmdProbe);
        r_msg2_main(panel, "addSubview:", probe, 0, 0, 0);
    }

    uint64_t close = cp_make_button("Tutup Panel", innerX, 280.0, innerW, 34.0);
    if (r_is_objc_ptr(close)) {
        cp_wire_button_command(close, panel, kCheatPanelCmdClose);
        r_msg2_main(panel, "addSubview:", close, 0, 0, 0);
    }

    r_msg2_main(win, "setHidden:", 0, 0, 0, 0);
    if (r_responds(win, "setNeedsLayout")) r_msg2_main(win, "setNeedsLayout", 0, 0, 0, 0);
    if (r_responds(win, "layoutIfNeeded")) r_msg2_main(win, "layoutIfNeeded", 0, 0, 0, 0);

    gCPWindow = win;
    gCPPanel = panel;
    gCPStatusLabel = status;
    gCPInvButton = inv;
    gCPProbeButton = probe;
    gCPCloseButton = close;
    gCPStaminaButton = stamina;
    gCPDamageButton = damage;
    gCPTeleportButton = teleport;

    printf("[CP] install OK win=0x%llx panel=0x%llx frame=%.0fx%.0f@%.0f,%.0f\n",
           win, panel, panelW, panelH, panelX, panelY);
    return true;
}

int cheatpanel_poll_command_in_session(void)
{
    uint64_t panel = gCPPanel;
    if (!r_is_objc_ptr(panel)) return 0;
    uint64_t selTag = r_sel("tag");
    uint64_t selSetTag = r_sel("setTag:");
    if (!selTag || !selSetTag) return 0;
    uint64_t tag = r_msg(panel, selTag, 0, 0, 0, 0);
    if (tag == 0) return 0;
    r_msg(panel, selSetTag, 0, 0, 0, 0);
    return (int)tag;
}

bool cheatpanel_set_status_in_session(const char *text)
{
    if (!r_is_objc_ptr(gCPStatusLabel)) return false;
    cp_set_text(gCPStatusLabel, text);
    return true;
}

bool cheatpanel_set_button_title_in_session(int command, const char *title)
{
    uint64_t button = 0;
    if (command == kCheatPanelCmdInvincible) button = gCPInvButton;
    else if (command == kCheatPanelCmdProbe) button = gCPProbeButton;
    else if (command == kCheatPanelCmdClose) button = gCPCloseButton;
    else if (command == kCheatPanelCmdUnlimitedStamina) button = gCPStaminaButton;
    else if (command == kCheatPanelCmdDamage2x) button = gCPDamageButton;
    else if (command == kCheatPanelCmdTeleport) button = gCPTeleportButton;
    if (!r_is_objc_ptr(button)) return false;
    uint64_t str = r_nsstr_retained(title ? title : "");
    if (!r_is_objc_ptr(str)) return false;
    r_msg2_main(button, "setTitle:forState:", str, 0, 0, 0);
    r_msg2_main(str, "release", 0, 0, 0, 0);
    return true;
}

bool cheatpanel_stop_in_session(void)
{
    bool had = r_is_objc_ptr(gCPWindow) || r_is_objc_ptr(gCPPanel);
    if (r_is_objc_ptr(gCPWindow))
        r_msg2_main(gCPWindow, "setHidden:", 1, 0, 0, 0);
    if (r_is_objc_ptr(gCPPanel))
        r_msg2_main(gCPPanel, "removeFromSuperview", 0, 0, 0, 0);
    printf("[CP] stop had=%d\n", had ? 1 : 0);
    gCPWindow = 0;
    gCPPanel = 0;
    gCPStatusLabel = 0;
    gCPInvButton = 0;
    gCPProbeButton = 0;
    gCPCloseButton = 0;
    gCPStaminaButton = 0;
    gCPDamageButton = 0;
    gCPTeleportButton = 0;
    return had;
}

void cheatpanel_forget_remote_state(void)
{
    gCPWindow = 0;
    gCPPanel = 0;
    gCPStatusLabel = 0;
    gCPInvButton = 0;
    gCPProbeButton = 0;
    gCPCloseButton = 0;
    gCPStaminaButton = 0;
    gCPDamageButton = 0;
    gCPTeleportButton = 0;
}
