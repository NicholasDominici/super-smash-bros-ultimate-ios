// Minimal floating Save States strip over the live game (iOS, iPadOS & iPhone Duo).
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

void dm_savestates_present_vc(void *hostVC, const char *title);
void dm_savestates_toggle_vc(void *hostVC, const char *title);

#ifdef __cplusplus
}
#endif
