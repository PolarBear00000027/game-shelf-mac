/*
 * ---- trackpad ----
 *
 * Makes Victoria II comfortable to play on a Mac trackpad (VIC2_TRACKPAD=0 turns it off):
 *
 *   slide two fingers       moves the map; over a list it scrolls the list
 *   pinch                   zooms the map around the pointer (so does sliding with Command held)
 *   tap Control             right-click; so does Control with a click on the map
 *   hold Option and move    holds the left button: draws a box around armies, drags a slider
 *   =                       speeds the game up, like +, which needs Shift on most keyboards
 *
 * A click that slips a little stays a click, and the map only starts to move at the edge of the screen
 * once the pointer has rested there for a moment. The wheel of a mouse still zooms.
 *
 * Wine passes a two-finger slide on as turns of a mouse wheel, which the game takes for zooming, and
 * does not pass a pinch on at all. So this has a second half, trackpad.m, that runs on the Mac side of
 * the same process, sees the gestures first and counts them in memory that both halves share.
 */
#include "trackpad.h"

IMPORT HANDLE WINAPI GetProcAddress(HANDLE, const char *);
IMPORT u32 WINAPI GetTickCount(void);
IMPORT HANDLE WINAPI GetForegroundWindow(void);
IMPORT BOOL WINAPI GetCursorPos(int *);

#define CAMERA_UPDATE    0x23f870   /* moves the camera; mostly called twice a frame, first for the edges and then for the rest */
#define MAP_INPUT        0x257d86   /* where the map starts to look at the clicks that no window took */
#define GROUND           0x0a1ef0   /* what is under a point of the screen, seen from the camera */
#define SET_HEIGHT       0x240590
#define LOOK_THROUGH     0x5eb690   /* makes the map be drawn, and GROUND look, through a camera */
#define SETTINGS         0x075500
#define LIST_WHEEL       0x5b4d10   /* where the list under the pointer gets a turn of the wheel */
#define MAP              0xe5870c   /* the address of the map */

#define ROW              24         /* points of sliding for a row of a list, where the height of the rows is not known */
#define LOW_ROW          12
#define HIGH_ROW         60         /* a list with rows higher than this moves faster than the fingers */
#define STEP             100        /* the game counts a wheel in hundredths */
#define PINCH_GAIN       1.5f       /* at the usual zoom speed */
#define USUAL_SPEED      50.0f      /* of the game's own sliders for scrolling and zooming */
#define EDGE             6          /* points; where the game itself starts to move the map */
#define EDGE_REST        250        /* milliseconds */
#define TOO_LONG_AGO     500        /* milliseconds; what was slid while the game was busy is forgotten */

#define WM_CHAR          0x102
#define WM_MOUSEWHEEL    0x20a

struct message { HANDLE window; u32 what, w, l, time; int x, y; };

struct event                                        /* the game's own list of what was clicked and typed */
{
    u32 key, message;
    u32 kind;                                       /* 0: mouse, 1: keyboard */
    void *mouse;
    u32 action;                                     /* 3: down, 4: up, 5: double click */
    u32 button;                                     /* 1: left, 2: right, 3: middle, 4: wheel */
    u8 taken;                                       /* by a window */
    struct event *next;
};

struct camera_call { void *keyboard; int map_width; void *events; float seconds; u32 edges; };

#define FLOAT(object, at) (*(float *)((u8 *)(object) + (at)))
#define INT(object, at)   (*(int *)((u8 *)(object) + (at)))
#define BYTE(object, at)  (*((u8 *)(object) + (at)))
#define METHOD(object, at) (*(void **)(*(u8 **)(object) + (at)))

static struct trackpad shared;
static BOOL (WINAPI *wine_peek)(struct message *, HANDLE, u32, u32, u32);
static BOOL ready;                                  /* the Mac half is at work */
static u32 tries, last_try;
static HANDLE game_window;
static u32 slide, last_round, last_camera;
static int seen_x, seen_y, seen_pinch, rest, row;
static enum { UNKNOWN, LOCKED, UNLOCKED, ASKED, ON_MAP, ON_LIST } where;   /* what the present slide moves */
static BOOL zoom_locked;
static u8 *unlocked;                                /* the camera whose lock is off for a moment */
static u32 asked_rounds, asked_passes;
u32 after_camera, after_list, game_set_height;
extern u8 camera_hook[], input_hook[], list_hook[];
int _fltused;                                       /* the compiler wants this where floats are used */
void WINAPI set_height(void *camera, float height);

static __inline float limit(float v, float low, float high) { return v < low ? low : v > high ? high : v; }

static float power(float x)                         /* e to the power of x */
{
    u32 halves = 0;
    for (; x > 0.1f || x < -0.1f; x *= 0.5f) halves++;
    for (x = 1 + x * (1 + x * (1 / 2.0f + x * (1 / 6.0f + x / 24))); halves; halves--) x *= x;
    return x;
}

/* ---- the Mac half ---- */

static const u16 library[] = L"\\??\\C:\\windows\\syswow64\\trackpad.so";

static BOOL start_mac_half(void)
{
    struct { u16 length, room; const u16 *text; } name = { sizeof(library) - 2, sizeof(library), library };
    static unsigned long long loaded[2];            /* the library, and its table of functions */
    HANDLE ntdll = GetModuleHandleA("ntdll.dll");
    long (WINAPI *query)(HANDLE, const void *, int, void *, u32, u32 *) = GetProcAddress(ntdll, "NtQueryVirtualMemory");
    long (WINAPI **call)(unsigned long long, u32, void *) = GetProcAddress(ntdll, "__wine_unix_call_dispatcher");
    unsigned long long argument = (u32)&shared;

    if (!query || !call) return 0;
    if (!loaded[1] && query((HANDLE)-1, &name, 1002 /* load a Mac library */, loaded, sizeof(loaded), 0)) return 0;
    shared.version = TRACKPAD_VERSION;
    return !(*call)(loaded[1], 0, &argument);
}

/* ---- input ---- */

static BOOL turn_wheel(struct message *m, int steps)
{
    int at[2] = { 0, 0 };

    GetCursorPos(at);
    m->window = game_window ? game_window : GetForegroundWindow();
    m->what = WM_MOUSEWHEEL;
    m->w = (u32)(steps * STEP) << 16;
    m->l = (at[0] & 0xffff) | (u32)at[1] << 16;
    m->time = last_round;
    m->x = at[0];
    m->y = at[1];
    return 1;
}

/*
 * The game has taken all input that was waiting. Returns 1 with a turn of the wheel in m if it should
 * get one more: of no steps, to find out what is under the pointer (if no window takes it, it reaches
 * the map, see before_camera), and of whole steps when that was a list.
 */
static BOOL round_over(struct message *m)
{
    u32 now = GetTickCount(), number = shared.slide;
    int by, steps;

    if (now - last_round > TOO_LONG_AGO)
    {
        seen_x = shared.slide_x;
        seen_y = shared.slide_y;
    }
    if (now - last_camera > TOO_LONG_AGO)           /* no map was drawn */
    {
        seen_pinch = shared.pinch;
        if (where == ON_MAP)
        {
            seen_x = shared.slide_x;
            seen_y = shared.slide_y;
        }
    }
    last_round = now;
    if (slide != number)
    {
        slide = number;
        seen_x = shared.from_x;
        seen_y = shared.from_y;
        rest = 0;
        row = ROW;
        where = UNKNOWN;
    }
    if (where == UNKNOWN && (shared.slide_x != seen_x || shared.slide_y != seen_y))
        where = zoom_locked && now - last_camera < 200 ? LOCKED : UNLOCKED;
    if (where == UNLOCKED)
    {
        where = ASKED;
        asked_rounds = asked_passes = 0;
        return turn_wheel(m, 0);
    }
    if (where == ASKED && now - last_camera > TOO_LONG_AGO && ++asked_rounds > 6)
        where = ON_LIST;                            /* there is no map here, as in the menus */
    if (where == ON_LIST)
    {
        by = shared.slide_y;
        rest += by - seen_y;
        seen_x = shared.slide_x;
        seen_y = by;
        steps = (rest + (rest > 0 ? 2 : -2) * row * FINE / 5) / (row * FINE);  /* the next row comes after 3/5 of it */
        if (steps)
        {
            rest -= steps * row * FINE;
            return turn_wheel(m, steps);
        }
    }
    return 0;
}

static BOOL WINAPI my_peek(struct message *m, HANDLE window, u32 first, u32 last, u32 remove)
{
    static BOOL added;
    BOOL all = remove == 1 && !window && !first && !last;

    if (wine_peek(m, window, first, last, remove))
    {
        if (all && m->what >= 0x200 && m->what <= WM_MOUSEWHEEL) game_window = m->window;
        return 1;
    }
    if (!all) return 0;
    if (!ready)
    {
        if (tries < 60 && GetTickCount() - last_try > 500)      /* Wine starts its own Mac side when it is first needed */
        {
            tries++;
            last_try = GetTickCount();
            ready = start_mac_half();
        }
        return 0;
    }
    if (!added && round_over(m)) return added = 1;
    added = 0;
    __atomic_fetch_add(&shared.rounds, 1, __ATOMIC_SEQ_CST);
    return 0;
}

/* The list that gets the wheel tells how high its rows are, so that it can keep up with the fingers. */
void WINAPI before_list(u8 *list, struct event *e)
{
    const struct node { void *row; struct node *before, *next; } *n;
    int size, high, all = 0;

    if (where != ASKED || e->kind || e->button != 4) return;
    list -= 4;
    high = ((short *)(list + 0xe8))[1];
    for (n = *(struct node **)(list + 0x60); n; n = n->next)
    {
        int this = ((short *(__thiscall *)(void *, int *))METHOD(n->row, 0x14))(n->row, &size)[1];
        if (!BYTE(list, 0x146)) { row = this; break; }      /* all rows are the same */
        all += this + INT(list, 0xec);
    }
    if (all > high) row = (all - high) / INT(list, 0x68);   /* here the game moves by a part of what does not fit */
    row = row < LOW_ROW ? LOW_ROW : row > HIGH_ROW ? HIGH_ROW : row;
}

/*
 * What the windows left of the clicks and keys goes to the map now. Control with a click is a right-click
 * on a Mac, but a few of the game's windows use it for "everywhere", so only the map gets it that way.
 */
void WINAPI before_map_input(u8 *view)
{
    static BOOL turned;
    struct event *e;

    if (!ready) return;
    for (e = *(struct event **)(view + 0x1cf8); e; e = e->next)
    {
        if (e->kind == 1 && e->message == WM_CHAR && e->key == '=' && !e->taken) e->key = '+';
        if (e->kind || e->button != 1) continue;
        if (e->action != 4)
        {
            void *keyboard = *(void **)(view + 0x1c);
            turned = !e->taken && ((u8 (__thiscall *)(void *))METHOD(keyboard, 0x30))(keyboard);
        }
        if (turned) e->button = 2;
        if (e->action == 4) turned = 0;
    }
}

/* ---- the camera ---- */

static void ground(const float *point, float *out)  /* the place on the map under a point of the screen, seen from the camera */
{
    ((void (WINAPI *)(void *, float *, const float *))(game + GROUND))(*(void **)(game + MAP), out, point);
}

static void look_through(u8 *camera)
{
    void *maker = *(void **)(*(u8 **)(game + MAP) + 0x2aac);
    if (maker) ((void *(WINAPI *)(void *, void *))(game + LOOK_THROUGH))(((u8 *(__thiscall *)(void *))METHOD(maker, 0x54))(maker) + 0x1c, camera);
}

static void move(u8 *camera, float x, float z, int width)
{
    float *to = &FLOAT(camera, 0x334), *at = &FLOAT(camera, 0x33c);    /* where it goes and where it is: x, z */
    float low = FLOAT(camera, 0x320), high = FLOAT(camera, 0x314);

    to[0] += x;
    at[0] += x;
    to[1] = limit(to[1] + z, low, high);
    at[1] = limit(at[1] + z, low, high);
    if (at[0] < 0) to[0] += width, at[0] += width;              /* the world is round */
    else if (at[0] >= width) to[0] -= width, at[0] -= width;
    /* the game only draws the map anew if it has a way to go */
    if (to[0] == at[0] && to[1] == at[1]) at[1] += to[1] > low + 1 ? -0.002f : 0.002f;
}

void WINAPI before_camera(u8 *camera, u8 *mouse, struct camera_call *call)
{
    static u32 off_edge;
    u32 now = GetTickCount(), edges, n;
    int at[2], x, y, by;
    float point[2], before[4], after[4], height, scale;
    u8 *settings;

    if (!ready || !BYTE(*(u8 **)(camera + 0x308), 0x6bca0)) return;
    ((int *(__thiscall *)(void *, int *))METHOD(mouse, 0x4c))(mouse, at);
    edges = (u8)call->edges;
    if (edges)
    {
        if (at[0] >= INT(camera, 0x324) + EDGE && at[0] <= INT(camera, 0x32c) - EDGE
            && at[1] >= INT(camera, 0x328) + EDGE && at[1] <= INT(camera, 0x330) - EDGE) off_edge = now;
        else if (now - off_edge < EDGE_REST) call->edges = 0;
    }
    if (!call->events) return;                      /* there is another call to come in this frame */
    last_camera = now;
    if (where == ASKED)
    {
        asked_passes++;
        if (BYTE(camera, 0x354)) where = ON_MAP;
        else if (asked_passes > 2) where = ON_LIST;
    }
    /* where countries are chosen, zooming is always locked, and then the game does not tell that the map got the wheel */
    if (unlocked && (unlocked != camera || (where != UNLOCKED && where != ASKED)))
    {
        if (unlocked == camera) BYTE(camera, 0x355) = 1;
        unlocked = 0;
    }
    if (where == LOCKED)
    {
        if (edges && BYTE(camera, 0x355))
        {
            unlocked = camera;
            BYTE(camera, 0x355) = 0;
        }
        where = UNLOCKED;
    }
    zoom_locked = edges && BYTE(camera, 0x355);
    if (edges) BYTE(camera, 0x354) = 0;             /* the game itself forgets to, there */
    settings = ((u8 *(*)(void))(game + SETTINGS))();
    point[0] = (float)at[0];
    point[1] = (float)at[1];

    by = shared.pinch;
    if (by != seen_pinch)
    {
        scale = PINCH_GAIN * limit(FLOAT(settings, 0x98) / USUAL_SPEED, 0.2f, 4) / FINER;
        height = FLOAT(camera, 0x344) * power(-(float)(by - seen_pinch) * scale);
        height = limit(height, (float)INT(camera, 0x34c), (float)INT(camera, 0x350));
        seen_pinch = by;
        if (!BYTE(camera, 0x355) && !unlocked && height != FLOAT(camera, 0x344))
        {
            ground(point, before);
            set_height(camera, height);
            look_through(camera);
            ground(point, after);
            move(camera, before[0] - after[0], before[2] - after[2], call->map_width);
        }
    }

    if (where != ON_MAP) return;
    x = shared.slide_x;
    y = shared.slide_y;
    if (x == seen_x && y == seen_y) return;
    if (!BYTE(camera, 0x356))
    {
        /* in parts, so that no part points far outside the screen, where the ground is far away */
        int far_x = x - seen_x, far_y = y - seen_y;
        u32 far = (u32)((far_x < 0 ? -far_x : far_x) + (far_y < 0 ? -far_y : far_y));
        n = far / (100 * FINE) + 1;
        scale = limit(FLOAT(settings, 0x90) / USUAL_SPEED, 0.2f, 4) / FINE;
        ground(point, before);
        point[0] += (float)far_x * scale / n;
        point[1] += (float)far_y * scale / n;
        ground(point, after);
        move(camera, (before[0] - after[0]) * n, (before[2] - after[2]) * n, call->map_width);
    }
    seen_x = x;
    seen_y = y;
}

/* ---- into the game ---- */

__asm__(
".intel_syntax noprefix\n"
"_camera_hook:\n"                             /* esi: the camera, edi: the mouse, on the stack: a camera_call */
"    lea eax, [esp+4]\n"
"    push eax\n"
"    push edi\n"
"    push esi\n"
"    call _before_camera@12\n"
"    push ebp\n"                              /* the instructions that the jump to here replaced */
"    mov ebp, esp\n"
"    and esp, -8\n"
"    jmp dword ptr [_after_camera]\n"
"_input_hook:\n"                              /* ebx: the view */
"    push ebx\n"
"    call _before_map_input@4\n"
"    mov eax, [ebx+0x1cf8]\n"                 /* the instruction that the call of this replaced */
"    ret\n"
"_list_hook:\n"                               /* ecx: a part of the list, on the stack: the event */
"    push ecx\n"
"    push dword ptr [esp+8]\n"
"    push ecx\n"
"    call _before_list@8\n"
"    pop ecx\n"
"    push ebp\n"                              /* the instructions that the jump to here replaced */
"    mov ebp, esp\n"
"    sub esp, 12\n"
"    jmp dword ptr [_after_list]\n"
".globl _set_height@8\n"
"_set_height@8:\n"                            /* the game wants the camera in esi and the height in xmm0 */
"    push esi\n"
"    mov esi, [esp+8]\n"
"    movss xmm0, dword ptr [esp+12]\n"
"    call dword ptr [_game_set_height]\n"
"    pop esi\n"
"    ret 8\n"
".att_syntax\n");

static void trackpad(void)
{
    static const struct { u32 at, room, sum; } known[] =        /* what this changes or calls */
    {
        { CAMERA_UPDATE, 37, 0x3be4881f }, { MAP_INPUT, 17, 0xfc2ef1ec }, { GROUND, 12, 0xe971d38e },
        { SET_HEIGHT, 12, 0xee339537 }, { LOOK_THROUGH, 14, 0x61c41424 }, { SETTINGS, 11, 0x420deff8 },
        { LIST_WHEEL, 17, 0xdc42f636 },
    };
    const struct { u32 at, code; const u8 *to; } hooks[] =
    {
        { CAMERA_UPDATE, 0xe9 /* jmp */, camera_hook }, { MAP_INPUT, 0xe8 /* call */, input_hook },
        { LIST_WHEEL, 0xe9, list_hook },
    };
    u32 *peek = import("user32.dll", "PeekMessageA"), old, n;

    if (!peek) return;
    for (n = 0; n < sizeof(known) / sizeof(*known); n++) if (!original(known[n].at, known[n].room, known[n].sum, NONE)) return;
    after_camera = game + CAMERA_UPDATE + 6;
    after_list = game + LIST_WHEEL + 6;
    game_set_height = game + SET_HEIGHT;
    for (n = 0; n < sizeof(hooks) / sizeof(*hooks); n++)
    {
        u8 *place = (u8 *)(game + hooks[n].at);
        if (!VirtualProtect(place, 6, 0x40, &old)) return;
        place[0] = (u8)hooks[n].code;
        *(u32 *)(place + 1) = (u32)hooks[n].to - (u32)(place + 5);
        place[5] = 0x90;
        VirtualProtect(place, 6, old, &old);
        FlushInstructionCache((HANDLE)-1, place, 6);
    }
    wine_peek = (void *)*peek;
    if (!VirtualProtect(peek, 4, 4, &old)) return;
    *peek = (u32)my_peek;
    VirtualProtect(peek, 4, old, &old);
}
