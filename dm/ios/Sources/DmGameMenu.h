// In-game menu interface: DmGameMenu.m builds the UIMenu opened by the gamepad's menu button (DmGamepad.m).
#pragma once
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

void *dm_game_menu(void);              // Retained UIMenu, rebuilt each time it opens
void front_savestates_open(void);      // front_ios.m: open Save States floating overlay
int dm_pad_layout(void);               // DmGamepad.m: 0 = 2D, 1 = 3D, 2 = Tap
bool dm_pad_layout_offered(int layout);
void dm_pad_layout_set(int layout);
void dm_gamepad_touch_feedback(bool on);

#ifdef __cplusplus
}
#endif
