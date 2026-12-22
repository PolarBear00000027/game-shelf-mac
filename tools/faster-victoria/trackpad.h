/* What the two halves of the trackpad controls share: trackpad.c runs in the game, trackpad.m on the Mac side. */
#define TRACKPAD_VERSION 1
#define FINE 256            /* slides are counted in 1/256 of a point */
#define FINER 65536         /* pinches in 1/65536, of the natural logarithm of the zoom */

struct trackpad
{
    unsigned version;                                       /* set by the game's half */

    /* written by the Mac half; these only ever count on, so the game's half looks at how far they got */
    volatile int slide_x, slide_y;                          /* how far two fingers have slid */
    volatile int pinch;
    volatile int from_x, from_y;                            /* where the count was when this slide began */
    volatile unsigned slide;                                /* number of this slide */

    /* written by the game's half */
    volatile unsigned rounds;                               /* how often the game has taken all waiting input */
};
