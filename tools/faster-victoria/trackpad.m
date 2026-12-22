/*
 * The Mac half of the trackpad controls for Victoria II (the other half is trackpad.c, which says what
 * they do).
 *
 * This library runs inside the game's own process, on the Mac side of Wine. It sees every event for
 * the game's window just before Wine does: it keeps the gestures that Wine cannot pass on and counts
 * them for the other half, and it turns the two easy keys into mouse buttons. It needs no permission,
 * because it only sees what the Mac sends to the game anyway.
 */
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <math.h>
#include "trackpad.h"

#define SLIP        5.0     /* points: a click that moves less than this stays where it was pressed */
#define START       3.0     /* points: Option starts to hold the button after this much */
#define TAP         0.4     /* seconds: Control is a right-click if it was down for less than this */
#define CLICK       0.06    /* seconds between the two halves of that click */
#define ZOOM_SLIDE  140.0   /* points of sliding with Command held for a zoom of 2.7 times */

static struct trackpad *shared;
static BOOL (*wine_handles)(id, SEL, NSEvent *);
static id wine;                                             /* the WineApplicationController */

static BOOL zooming, glide_over;                            /* about the present slide */
static NSEventType held;                                    /* the real button that is down: its "down" event, or 0 */
static BOOL slipped;
static CGPoint pressed_at;
static BOOL control_alone;
static NSTimeInterval control_since;
static enum { UP, READY, DOWN } option;                     /* Option as the left button */
static __weak NSWindow *pressed_in;                          /* the window of the button that the keys pressed */
static CGPoint option_at;
static unsigned option_round;
static NSTimeInterval option_since;

static CGPoint place(NSEvent *e) { return CGEventGetLocation(e.CGEvent); }

static CGPoint pointer(void)
{
    NSPoint p = [NSEvent mouseLocation];
    return CGPointMake(p.x, NSMaxY(NSScreen.screens.firstObject.frame) - p.y);
}

static BOOL ours(NSWindow *w)
{
    static Class kind;
    if (!kind) kind = NSClassFromString(@"WineWindow");
    return kind && [w isKindOfClass:kind];
}

/* Presses or releases a button of the mouse for Wine. */
static BOOL button(NSEventType type, CGPoint at)
{
    NSPoint p = NSMakePoint(at.x, NSMaxY(NSScreen.screens.firstObject.frame) - at.y);
    NSWindow *w = [NSApp windowWithWindowNumber:[NSWindow windowNumberAtPoint:p belowWindowWithWindowNumber:0]];
    CGEventRef e, copy;

    if (type == NSEventTypeLeftMouseUp || type == NSEventTypeRightMouseUp) w = pressed_in;  /* wherever it is now */
    if (!ours(w)) return NO;
    pressed_in = w;
    e = [NSEvent mouseEventWithType:type location:[w convertPointFromScreen:p] modifierFlags:0
                          timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
                            context:nil eventNumber:0 clickCount:1 pressure:1].CGEvent;
    if (!e || !(copy = CGEventCreateCopy(e))) return NO;
    /* a right button made this way still has the number of the left one, and Wine goes by the number */
    if (type == NSEventTypeRightMouseDown || type == NSEventTypeRightMouseUp)
        CGEventSetIntegerValueField(copy, kCGMouseEventButtonNumber, kCGMouseButtonRight);
    wine_handles(wine, @selector(handleEvent:), [NSEvent eventWithCGEvent:copy]);
    CFRelease(copy);
    return YES;
}

static void let_go(void)                                    /* of everything the keys hold */
{
    if (option == DOWN) button(NSEventTypeLeftMouseUp, pointer());
    option = UP;
    control_alone = NO;
}

static BOOL slide(NSEvent *e)
{
    NSEventPhase fingers = e.phase, glide = e.momentumPhase;

    if (!e.hasPreciseScrollingDeltas || !(fingers || glide)) return NO;     /* a mouse with a wheel */
    if (!ours(e.window)) return NO;
    control_alone = NO;
    if (fingers & NSEventPhaseBegan)
    {
        glide_over = NO;
        zooming = (e.modifierFlags & NSEventModifierFlagCommand) != 0;
        shared->from_x = shared->slide_x;
        shared->from_y = shared->slide_y;
        __atomic_fetch_add(&shared->slide, 1, __ATOMIC_SEQ_CST);
    }
    if (glide && (glide_over || zooming)) return YES;
    if (zooming) __atomic_fetch_add(&shared->pinch, (int)lrint(e.scrollingDeltaY / ZOOM_SLIDE * FINER), __ATOMIC_SEQ_CST);
    else
    {
        __atomic_fetch_add(&shared->slide_x, (int)lrint(e.scrollingDeltaX * FINE), __ATOMIC_SEQ_CST);
        __atomic_fetch_add(&shared->slide_y, (int)lrint(e.scrollingDeltaY * FINE), __ATOMIC_SEQ_CST);
    }
    return YES;
}

static BOOL pinch(NSEvent *e)
{
    double by = e.magnification;

    if (!ours(e.window)) return NO;
    control_alone = NO;
    glide_over = YES;
    if (by > -0.9) __atomic_fetch_add(&shared->pinch, (int)lrint(log1p(by) * FINER), __ATOMIC_SEQ_CST);
    return YES;
}

/* A finger that presses the trackpad often moves the pointer a little, and the game then draws a box
 * instead of selecting what was clicked. So the pointer stays put until it has moved more than that. */
static BOOL click(NSEvent *e, NSEventType type)
{
    BOOL left = type == NSEventTypeLeftMouseDown || type == NSEventTypeLeftMouseUp || type == NSEventTypeLeftMouseDragged;
    CGPoint at = place(e);

    control_alone = NO;
    glide_over = YES;
    if (option == READY) option = UP;
    if (option == DOWN && left && type != NSEventTypeLeftMouseDragged) return YES;     /* it is down already */
    switch (type)
    {
    case NSEventTypeLeftMouseDown:
    case NSEventTypeRightMouseDown:
        held = type;
        slipped = NO;
        pressed_in = e.window;
        pressed_at = at;
        return NO;
    case NSEventTypeLeftMouseDragged:
    case NSEventTypeRightMouseDragged:
        if (!held || slipped) return NO;
        if (hypot(at.x - pressed_at.x, at.y - pressed_at.y) < SLIP) return YES;
        slipped = YES;
        return NO;
    default:
        if (held != type - 1) return NO;
        held = 0;
        if (slipped || CGPointEqualToPoint(at, pressed_at)) return NO;
        return button(type, pressed_at);
    }
}

static BOOL moved(NSEvent *e)
{
    CGPoint at;

    if (option == UP) return NO;
    at = place(e);
    if (option == READY)
    {
        if (hypot(at.x - option_at.x, at.y - option_at.y) < START) return NO;
        if (!button(NSEventTypeLeftMouseDown, option_at)) { option = UP; return NO; }
        option = DOWN;
        option_round = shared->rounds;
        option_since = e.timestamp;
        glide_over = YES;
    }
    /* the game looks at where the pointer is when it takes the press, so it must see that before the next move */
    return shared->rounds - option_round < 2 && e.timestamp - option_since < 0.08;
}

static BOOL key(NSEvent *e)                                 /* one of Shift, Control, Option, Command and so on */
{
    NSEventModifierFlags all = e.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagControl
        | NSEventModifierFlagOption | NSEventModifierFlagCommand);

    switch (e.keyCode)
    {
    case 58: case 61:                                       /* Option: Wine has no use for it */
        if (option == UP && all == NSEventModifierFlagOption && !held)
        {
            option = READY;
            option_at = pointer();
        }
        else if (!(all & NSEventModifierFlagOption))
        {
            if (option == DOWN) button(NSEventTypeLeftMouseUp, pointer());
            option = UP;
        }
        control_alone = NO;
        return YES;
    case 59: case 62:                                       /* Control: Wine and the game must know about it too */
        if (all == NSEventModifierFlagControl && !held && option == UP)
        {
            control_alone = YES;
            control_since = e.timestamp;
        }
        else if (control_alone && !all)
        {
            NSTimeInterval down = e.timestamp - control_since;
            control_alone = NO;
            /* a shortcut of the Mac, such as Control and an arrow, never gets here: only its Control does */
            if (down < TAP && CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGEventKeyDown) > down)
            {
                CGPoint at = pointer();
                dispatch_async(dispatch_get_main_queue(), ^{    /* once Control itself is up */
                    if (!button(NSEventTypeRightMouseDown, at)) return;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(CLICK * NSEC_PER_SEC)), dispatch_get_main_queue(),
                                   ^{ button(NSEventTypeRightMouseUp, at); });
                });
            }
        }
        else control_alone = NO;
        return NO;
    default:
        control_alone = NO;
        if (option == READY) option = UP;
        return NO;
    }
}

static BOOL handle(id self, SEL name, NSEvent *e)
{
    NSEventType type = e.type;
    BOOL done = NO;

    wine = self;
    switch (type)
    {
    case NSEventTypeScrollWheel: done = slide(e); break;
    case NSEventTypeMagnify: done = pinch(e); break;
    case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp: case NSEventTypeLeftMouseDragged:
    case NSEventTypeRightMouseDown: case NSEventTypeRightMouseUp: case NSEventTypeRightMouseDragged: done = click(e, type); break;
    case NSEventTypeMouseMoved: done = moved(e); break;
    case NSEventTypeFlagsChanged: done = key(e); break;
    case NSEventTypeKeyDown:
        control_alone = NO;
        if (option == READY) option = UP;
        break;
    default: break;
    }
    return done || wine_handles(self, name, e);
}

static int begin(void *argument)
{
    struct trackpad *with = *(struct trackpad **)argument;
    Class kind = objc_getClass("WineApplicationController");
    Method m = kind ? class_getInstanceMethod(kind, @selector(handleEvent:)) : NULL;

    if (!m || with->version != TRACKPAD_VERSION) return 1;
    if (shared) return 0;
    shared = with;
    wine_handles = (BOOL (*)(id, SEL, NSEvent *))method_getImplementation(m);
    method_setImplementation(m, (IMP)handle);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *n) { let_go(); }];
    });
    return 0;
}

__attribute__((visibility("default"))) int (*const __wine_unix_call_funcs[])(void *) = { begin };
__attribute__((visibility("default"))) int (*const __wine_unix_call_wow64_funcs[])(void *) = { begin };
