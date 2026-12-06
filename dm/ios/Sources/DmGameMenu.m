// Native UIKit in-game menu opened by the virtual gamepad's menu button (DmGamepad.m).
// Exposes Save States at the top alongside the controller layout selector.
#import <UIKit/UIKit.h>
#import "DmGameMenu.h"

extern int dm_pad_layout(void) __attribute__((weak_import));
extern bool dm_pad_layout_offered(int layout) __attribute__((weak_import));
extern void dm_pad_layout_set(int layout) __attribute__((weak_import));

static NSArray<UIMenuElement *> *dm_game_menu_items(void) {
    NSMutableArray<UIMenuElement *> *sections = [NSMutableArray array];

    UIAction *ssOpen = [UIAction actionWithTitle:@"Save States"
                                           image:[UIImage systemImageNamed:@"square.stack.3d.up.fill"]
                                      identifier:nil
                                         handler:^(__kindof UIAction *a) {
        (void)a;
        front_savestates_open();
    }];
    [sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ssOpen]]];

    if (dm_pad_layout && dm_pad_layout_offered && dm_pad_layout_set) {
        NSArray<NSString *> *names = @[@"2D", @"3D", @"Tap"];
        int cur = dm_pad_layout();
        NSMutableArray<UIAction *> *layouts = [NSMutableArray array];
        for (int l = 0; l < 3; l++) {
            if (!dm_pad_layout_offered(l)) continue;
            UIAction *act = [UIAction actionWithTitle:names[l]
                                                image:nil
                                           identifier:nil
                                              handler:^(__kindof UIAction *a) {
                (void)a;
                dm_pad_layout_set(l);
            }];
            act.state = (cur == l) ? UIMenuElementStateOn : UIMenuElementStateOff;
            [layouts addObject:act];
        }
        if (layouts.count > 0) {
            UIMenu *layoutMenu = [UIMenu menuWithTitle:@"Controller layout"
                                                 image:nil
                                            identifier:nil
                                               options:UIMenuOptionsSingleSelection
                                              children:layouts];
            [sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[layoutMenu]]];
        }
    }

    return sections;
}

void *dm_game_menu(void) {
    UIDeferredMenuElement *deferred = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        completion(dm_game_menu_items());
    }];
    UIMenu *menu = [UIMenu menuWithTitle:@"" children:@[deferred]];
    return (__bridge_retained void *)menu;
}
