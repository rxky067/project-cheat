//
//  cheatpanel.h
//  lara — compact floating cheat panel rendered in SpringBoard via RemoteCall.
//  Buttons only mutate the panel's -tag; lara's control loop polls it and
//  applies the actual game-process writes.
//

#ifndef cheatpanel_h
#define cheatpanel_h

#include <stdbool.h>

enum {
    kCheatPanelCmdNone           = 0,
    kCheatPanelCmdInvincible   = 1,
    kCheatPanelCmdProbe        = 2,
    kCheatPanelCmdClose        = 3,
    kCheatPanelCmdUnlimitedStamina = 4,
    kCheatPanelCmdDamage2x     = 5,
    kCheatPanelCmdTeleport     = 6,
};

bool cheatpanel_install_in_session(void);
int  cheatpanel_poll_command_in_session(void);
bool cheatpanel_set_status_in_session(const char *text);
bool cheatpanel_set_button_title_in_session(int command, const char *title);
bool cheatpanel_stop_in_session(void);
void cheatpanel_forget_remote_state(void);

#endif /* cheatpanel_h */
