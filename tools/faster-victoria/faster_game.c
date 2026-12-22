/*
 * Three speed-ups for Victoria II under Wine: a faster memory layout, faster versions of three small
 * routines the game calls millions of times a day, and a cure for one look-up that gets slower the
 * longer you play.
 *
 * This DLL is loaded as winmm.dll and forwards every winmm function to Wine's own copy
 * (winmm_orig.dll). It only does something in the one version of v2game.exe it knows, and it works
 * in memory only: no game file is changed.
 *
 * Memory layout (VIC2_FAST_MEMORY=0 turns it off)
 *
 * The game keeps millions of small objects in memory and walks through them every game day. Wine's
 * general-purpose heap mixes objects of different kinds in the same areas and puts 8 bytes of its own
 * in front of each one, so the processor often waits for memory that a tighter layout would already
 * have at hand.
 *
 * So this DLL answers the game's heap calls itself for blocks of up to 1 KB: blocks of one size that
 * were asked for by the same place in the game, so objects of the same kind, share 16 KB pages and
 * lie side by side. Larger blocks still go to Wine.
 *
 * Faster routines and the look-up (VIC2_FAST_CODE=0 turns them off)
 *
 * The game was built for processors and a compiler from before 2010. Its 64-bit divide, its
 * decimal-to-whole-number routine and its name look-up give the same results with far fewer
 * instructions when written for what the game really does, see "faster routines" below. The look-up
 * that gets slower is the one for a country's capital, see "capital" below.
 *
 * Built without Windows headers or a C library, so that Apple's clang can compile it: see build.sh.
 */
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef int BOOL;
typedef void *HANDLE;
#define WINAPI __stdcall
#define IMPORT __declspec(dllimport)

IMPORT HANDLE WINAPI GetModuleHandleA(const char *);
IMPORT HANDLE WINAPI GetProcessHeap(void);
IMPORT u32 WINAPI GetEnvironmentVariableA(const char *, char *, u32);
IMPORT BOOL WINAPI DisableThreadLibraryCalls(HANDLE);
IMPORT BOOL WINAPI VirtualProtect(void *, u32, u32, u32 *);
IMPORT BOOL WINAPI FlushInstructionCache(HANDLE, const void *, u32);
IMPORT void *WINAPI VirtualAlloc(void *, u32, u32, u32);
IMPORT void WINAPI Sleep(u32);
unsigned long __readfsdword(unsigned long);

/* the one version of v2game.exe this knows (3.04), and two places in it */
#define GAME_TIMESTAMP   0x568aa153
#define GAME_IMAGE_SIZE  0x01092000
#define MALLOC_RETURN    0x6b04e7   /* in malloc, just after its call of HeapAlloc */
#define NEW_RETURN       0x6ae9ce   /* in operator new, just after its call of malloc */

#define MAX_BLOCK        1024       /* bytes; larger blocks stay with Wine */
#define SIZES            (MAX_BLOCK / 8)
#define PAGE_SIZE        0x4000
#define PAGE_SHIFT       14
#define PAGES            (1u << (32 - PAGE_SHIFT))
#define POOL_SIZE        0x100000   /* what is asked from Wine at a time */
#define MAX_KINDS        16384
#define HASH_SIZE        32768
#define SHARED_BLOCKS    64         /* a kind gets pages of its own after this many blocks */

#define HEAP_REALLOC_IN_PLACE_ONLY 0x10
#define HEAP_ZERO_MEMORY           0x08

struct page                         /* one for every 16 KB of the address space */
{
    u32 free;                       /* first returned block; each one holds the address of the next */
    u32 next, prev;                 /* neighbours in the list of pages with room, or of empty pages */
    u16 handed_out;                 /* blocks handed out for the first time, from the start of the page */
    u16 used;                       /* blocks in use now */
    u16 kind;                       /* 0: not one of ours */
    u16 listed;                     /* in its kind's list of pages with room */
};

struct kind                         /* 1 to SIZES: shared by all small kinds of that size */
{
    u32 place;                      /* the place in the game that asks for these blocks */
    u32 blocks;                     /* how many it has asked for */
    u32 page;                       /* the page new blocks come from */
    u32 with_room;                  /* its other pages that have room */
    u16 units;                      /* block size in 8 bytes */
    u16 per_page;
};

static struct page *pages;
static struct kind *kinds;
static u16 *hash;
static u32 last_kind = SIZES, empty_pages, pool, pool_end, game;
static HANDLE process_heap;
static volatile long busy;

static void *(WINAPI *wine_alloc)(HANDLE, u32, u32);
static BOOL (WINAPI *wine_free)(HANDLE, u32, void *);
static void *(WINAPI *wine_realloc)(HANDLE, u32, void *, u32);
static u32 (WINAPI *wine_size)(HANDLE, u32, const void *);

static void lock(void)
{
    u32 tries = 0;
    while (_InterlockedExchange(&busy, 1))
        if (++tries > 200) Sleep(tries > 2000);
}

static void unlock(void)
{
    __atomic_store_n(&busy, 0, __ATOMIC_RELEASE);
}

static u32 find_kind(u32 place, u32 units)
{
    u32 slot = ((place * 0x9E3779B1u) ^ (units * 0x85EBCA6Bu)) >> 17, k;

    for (;; slot = (slot + 1) % HASH_SIZE)
    {
        if (!(k = hash[slot]))
        {
            if (last_kind == MAX_KINDS - 1) return units;
            hash[slot] = (u16)(k = ++last_kind);
            kinds[k].place = place;
            kinds[k].units = (u16)units;
            return k;
        }
        if (kinds[k].place == place && kinds[k].units == units) return k;
    }
}

static void unlist(struct kind *k, struct page *p)
{
    if (p->prev) pages[p->prev].next = p->next; else k->with_room = p->next;
    if (p->next) pages[p->next].prev = p->prev;
    p->next = p->prev = 0;
    p->listed = 0;
}

static void *take(u32 place, HANDLE heap, u32 flags, u32 size)
{
    u32 units = size ? (size + 7) / 8 : 1, number, i, *block, *w;
    struct kind *k;
    struct page *p;

    lock();
    number = find_kind(place, units);
    if (++kinds[number].blocks <= SHARED_BLOCKS) number = units;
    k = &kinds[number];
    for (;;)
    {
        if (k->page)
        {
            p = &pages[k->page];
            if (p->free)
            {
                block = (u32 *)p->free;
                p->free = *block;
                break;
            }
            if (p->handed_out < k->per_page)
            {
                block = (u32 *)((k->page << PAGE_SHIFT) + p->handed_out++ * units * 8);
                break;
            }
        }
        if (k->with_room)
        {
            k->page = k->with_room;
            unlist(k, &pages[k->page]);
            continue;
        }
        if (empty_pages)
        {
            i = empty_pages;
            empty_pages = pages[i].next;
        }
        else
        {
            if (pool == pool_end)
            {
                pool = (u32)VirtualAlloc(0, POOL_SIZE, 0x3000 /* reserve, commit */, 4 /* read, write */);
                if (!pool)
                {
                    pool_end = 0;
                    unlock();
                    return wine_alloc(heap, flags, size);
                }
                pool_end = pool + POOL_SIZE;
            }
            i = pool >> PAGE_SHIFT;
            pool += PAGE_SIZE;
        }
        p = &pages[i];
        p->free = p->next = p->prev = 0;
        p->handed_out = p->used = p->listed = 0;
        p->kind = (u16)number;
        k->units = (u16)units;
        k->per_page = (u16)(PAGE_SIZE / (units * 8));
        k->page = i;
    }
    p->used++;
    unlock();

    if (flags & HEAP_ZERO_MEMORY) for (w = block, i = units * 2; i; i--) *w++ = 0;
    /* HeapSize counts in steps of 8 bytes here, so what lies past the asked size must read as zero */
    else if (size % 8) block[units * 2 - 1] = block[units * 2 - 2] = 0;
    return block;
}

static void *WINAPI my_alloc(HANDLE heap, u32 flags, u32 size)
{
    u32 *frame = __builtin_frame_address(0), place = 0;

    if (size > MAX_BLOCK || heap == process_heap) return wine_alloc(heap, flags, size);
    if (frame[1] - game == MALLOC_RETURN)
    {
        frame = (u32 *)frame[0];                        /* malloc's frame */
        place = frame[1];
        if (place - game == NEW_RETURN) place = ((u32 *)frame[0])[1];
    }
    return take(place, heap, flags, size);
}

static BOOL WINAPI my_free(HANDLE heap, u32 flags, void *block)
{
    u32 number = (u32)block >> PAGE_SHIFT;
    struct page *p = &pages[number];
    struct kind *k;

    if (!p->kind) return wine_free(heap, flags, block);
    lock();
    k = &kinds[p->kind];
    *(u32 *)block = p->free;
    p->free = (u32)block;
    p->used--;
    if (number != k->page)
    {
        if (!p->used)
        {
            if (p->listed) unlist(k, p);
            p->kind = 0;
            p->free = 0;
            p->next = empty_pages;
            empty_pages = number;
        }
        else if (!p->listed)
        {
            p->listed = 1;
            p->prev = 0;
            p->next = k->with_room;
            if (k->with_room) pages[k->with_room].prev = number;
            k->with_room = number;
        }
    }
    unlock();
    return 1;
}

static void *WINAPI my_realloc(HANDLE heap, u32 flags, void *block, u32 size)
{
    u32 number = pages[(u32)block >> PAGE_SHIFT].kind, words, i;
    u32 *from = block, *to;

    if (!number) return wine_realloc(heap, flags, block, size);
    words = kinds[number].units * 2;
    if (size <= words * 4) return block;
    if (flags & HEAP_REALLOC_IN_PLACE_ONLY) return 0;
    to = size > MAX_BLOCK ? wine_alloc(heap, flags, size) : take(kinds[number].place, heap, flags, size);
    if (!to) return 0;
    for (i = 0; i < words; i++) to[i] = from[i];
    my_free(heap, 0, block);
    return to;
}

static u32 WINAPI my_size(HANDLE heap, u32 flags, const void *block)
{
    u32 number = pages[(u32)block >> PAGE_SHIFT].kind;
    return number ? kinds[number].units * 8 : wine_size(heap, flags, block);
}

static BOOL same(const char *a, const char *b)      /* ignores case; b in lower case */
{
    for (; *b; a++, b++) if ((*a >= 'A' && *a <= 'Z' ? *a + 32 : *a) != *b) return 0;
    return !*a;
}

static u32 *import(const char *dll, const char *name)  /* where the game keeps the address of a function */
{
    u32 *d = (u32 *)(game + *(u32 *)(game + *(u32 *)(game + 0x3c) + 0x80));

    for (; d[3]; d += 5)
    {
        u32 *names = (u32 *)(game + d[0]), *slots = (u32 *)(game + d[4]);
        const char *a, *b;
        if (!same((char *)game + d[3], dll)) continue;
        for (; *names; names++, slots++)
        {
            if (*names >> 31) continue;
            for (a = (char *)game + *names + 2, b = name; *a && *a == *b; a++, b++);
            if (*a == *b) return slots;
        }
    }
    return 0;
}

/*
 * ---- faster routines ----
 *
 * Each one is copied over the original in memory, before the game starts to run, and only if the
 * original's bytes are exactly the ones expected.
 *
 * divide: signed 64-bit division, cut towards zero. In 98.5% of the game's divisions the divisor is
 * a positive 32-bit number and the result fits in 32 bits, which one div instruction can do. All
 * other cases, division by zero included, go to the original algorithm in divide_slow.
 *
 * to_whole: the value on top of the x87 stack as a 64-bit whole number, cut towards zero. fisttp
 * does that in one instruction (the original is from before SSE3).
 *
 * look_up: finds a name (a flag, such as in has_global_flag) in a tree of letters, ignoring case. The
 * original calls tolower for every node it passes; this one works out each letter of the name once.
 * If the game ever switches the C library to another locale, look_up_slow does it the original way.
 */
#define DIVIDE           0x6c02a0
#define TO_WHOLE         0x731c36
#define LOOK_UP          0x5e6c10
#define TO_LOWER         0x6aedb6
#define LOCALE_CHANGED   0xb1fc74
#define USUAL_ADDRESS    0x400000
#define NONE             0x80000000u

extern u8 divide[], divide_jump[], divide_end[], to_whole[], to_whole_end[];
extern u8 look_up[], look_up_flag[], look_up_jump[], look_up_end[];
u32 game_to_lower;

__asm__(
".intel_syntax noprefix\n"
".p2align 4\n"
"_divide:\n"
"    mov ecx, [esp+12]\n"
"    mov edx, [esp+8]\n"
"    mov eax, [esp+4]\n"
"    cmp dword ptr [esp+16], 0\n"
"    jne _divide_jump\n"
"    test edx, edx\n"
"    js 1f\n"
"    cmp edx, ecx\n"
"    jae _divide_jump\n"
"    div ecx\n"
"    xor edx, edx\n"
"    ret 16\n"
"1:  neg eax\n"
"    adc edx, 0\n"
"    neg edx\n"
"    cmp edx, ecx\n"
"    jae _divide_jump\n"
"    div ecx\n"
"    xor edx, edx\n"
"    neg eax\n"
"    sbb edx, 0\n"
"    ret 16\n"
"_divide_jump:\n"
"    .byte 0xe9\n"
"    .long _divide_slow - _divide_end\n"
"_divide_end:\n"
".p2align 4\n"
"_divide_slow:\n"
"    push edi\n"
"    push esi\n"
"    push ebx\n"
"    xor edi, edi\n"
"    mov eax, [esp+20]\n"
"    or eax, eax\n"
"    jge 1f\n"
"    inc edi\n"
"    mov edx, [esp+16]\n"
"    neg eax\n"
"    neg edx\n"
"    sbb eax, 0\n"
"    mov [esp+20], eax\n"
"    mov [esp+16], edx\n"
"1:  mov eax, [esp+28]\n"
"    or eax, eax\n"
"    jge 2f\n"
"    inc edi\n"
"    mov edx, [esp+24]\n"
"    neg eax\n"
"    neg edx\n"
"    sbb eax, 0\n"
"    mov [esp+28], eax\n"
"    mov [esp+24], edx\n"
"2:  or eax, eax\n"
"    jne 3f\n"
"    mov ecx, [esp+24]\n"
"    mov eax, [esp+20]\n"
"    xor edx, edx\n"
"    div ecx\n"
"    mov ebx, eax\n"
"    mov eax, [esp+16]\n"
"    div ecx\n"
"    mov edx, ebx\n"
"    jmp 6f\n"
"3:  mov ebx, eax\n"
"    mov ecx, [esp+24]\n"
"    mov edx, [esp+20]\n"
"    mov eax, [esp+16]\n"
"4:  shr ebx, 1\n"
"    rcr ecx, 1\n"
"    shr edx, 1\n"
"    rcr eax, 1\n"
"    or ebx, ebx\n"
"    jne 4b\n"
"    div ecx\n"
"    mov esi, eax\n"
"    mul dword ptr [esp+28]\n"
"    mov ecx, eax\n"
"    mov eax, [esp+24]\n"
"    mul esi\n"
"    add edx, ecx\n"
"    jb 5f\n"
"    cmp edx, [esp+20]\n"
"    ja 5f\n"
"    jb 7f\n"
"    cmp eax, [esp+16]\n"
"    jbe 7f\n"
"5:  dec esi\n"
"7:  xor edx, edx\n"
"    mov eax, esi\n"
"6:  dec edi\n"
"    jne 8f\n"
"    neg edx\n"
"    neg eax\n"
"    sbb edx, 0\n"
"8:  pop ebx\n"
"    pop esi\n"
"    pop edi\n"
"    ret 16\n"
".p2align 4\n"
"_to_whole:\n"
"    lea esp, [esp-8]\n"
"    fisttp qword ptr [esp]\n"
"    pop eax\n"
"    pop edx\n"
"    ret\n"
"_to_whole_end:\n"
".p2align 4\n"
"_look_up:\n"                              /* eax: address of the tree's root; on the stack: the name */
"    .byte 0x83, 0x3d\n"                   /* cmp dword ptr [LOCALE_CHANGED], 0 */
"_look_up_flag:\n"
"    .long 0\n"
"    .byte 0\n"
"    jne _look_up_jump\n"
"    push esi\n"
"    push ebx\n"
"    mov esi, [esp+12]\n"
"    mov eax, [eax]\n"
"    test eax, eax\n"
"    je 6f\n"
"1:  movsx ebx, byte ptr [esi]\n"          /* the next letter, in lower case */
"    lea ecx, [ebx-0x41]\n"
"    cmp ecx, 25\n"
"    ja 2f\n"
"    add ebx, 32\n"
"2:  movsx ecx, byte ptr [eax+4]\n"
"    cmp ebx, ecx\n"
"    jl 4f\n"
"    jg 3f\n"
"    cmp byte ptr [esi+1], 0\n"
"    je 5f\n"
"    inc esi\n"
"    mov eax, [eax+16]\n"
"    test eax, eax\n"
"    jne 1b\n"
"    jmp 6f\n"
"3:  mov eax, [eax+12]\n"
"    test eax, eax\n"
"    jne 2b\n"
"    jmp 6f\n"
"4:  mov eax, [eax+8]\n"
"    test eax, eax\n"
"    jne 2b\n"
"    jmp 6f\n"
"5:  mov eax, [eax]\n"
"6:  pop ebx\n"
"    pop esi\n"
"    ret 4\n"
"_look_up_jump:\n"
"    .byte 0xe9\n"
"    .long _look_up_slow - _look_up_end\n"
"_look_up_end:\n"
".p2align 4\n"
"_look_up_slow:\n"
"    push ebp\n"
"    mov ebp, esp\n"
"    push ebx\n"
"    mov ebx, [ebp+8]\n"
"    push esi\n"
"    mov esi, eax\n"
"    cmp dword ptr [esi], 0\n"
"    push edi\n"
"    je 4f\n"
"1:  movsx eax, byte ptr [ebx]\n"
"    mov edi, [esi]\n"
"    push eax\n"
"    call dword ptr [_game_to_lower]\n"
"    movsx ecx, byte ptr [edi+4]\n"
"    add esp, 4\n"
"    sub eax, ecx\n"
"    jne 2f\n"
"    cmp byte ptr [ebx+1], al\n"
"    je 5f\n"
"    inc ebx\n"
"    lea esi, [edi+16]\n"
"    jmp 3f\n"
"2:  lea esi, [edi+12]\n"
"    test eax, eax\n"
"    jg 3f\n"
"    lea esi, [edi+8]\n"
"3:  cmp dword ptr [esi], 0\n"
"    jne 1b\n"
"4:  pop edi\n"
"    pop esi\n"
"    xor eax, eax\n"
"    pop ebx\n"
"    pop ebp\n"
"    ret 4\n"
"5:  mov edx, [esi]\n"
"    mov eax, [edx]\n"
"    pop edi\n"
"    pop esi\n"
"    pop ebx\n"
"    pop ebp\n"
"    ret 4\n"
".att_syntax\n");

static const struct routine
{
    u32 at, room;                                   /* where the original is, and its size in bytes */
    u32 sum;                                        /* of its bytes, to be sure that it is the original */
    const u8 *from, *to;                            /* the new one */
    const u8 *jump;                                 /* a jump in it to code that stays in this DLL */
    const u8 *flag;                                 /* where it needs the address of LOCALE_CHANGED */
} routines[] =
{
    { DIVIDE,   170, 0x0184021a, divide, divide_end, divide_jump, 0 },
    { TO_WHOLE, 117, 0x9b270b53, to_whole, to_whole_end, 0, 0 },
    { LOOK_UP,  96,  0xbc0ed946, look_up, look_up_end, look_up_jump, look_up_flag },
};

/* whether the game has the expected bytes there; relocated: where in them an address of the game is */
static BOOL original(u32 at, u32 room, u32 expected, u32 relocated)
{
    const u8 *place = (u8 *)(game + at);
    u32 sum = 0, i;
    u8 b;

    for (i = 0; i < room; i++)
    {
        b = place[i];
        if (i - relocated < 4)                      /* as if the game were loaded at its usual address */
            b = (u8)((*(u32 *)(place + relocated) - game + USUAL_ADDRESS) >> (i - relocated) * 8);
        sum = (sum ^ b) * 0x01000193u;
    }
    return sum == expected;
}

static void faster_routines(void)
{
    u32 n;

    game_to_lower = game + TO_LOWER;
    for (n = 0; n < sizeof(routines) / sizeof(*routines); n++)
    {
        const struct routine *r = &routines[n];
        u8 *place = (u8 *)(game + r->at);
        u32 length = r->to - r->from, old, i;

        if (length > r->room || !original(r->at, r->room, r->sum, NONE)) continue;
        if (!VirtualProtect(place, r->room, 0x40 /* read, write, run */, &old)) continue;
        for (i = 0; i < r->room; i++) place[i] = i < length ? r->from[i] : 0xcc;
        if (r->jump) *(u32 *)(place + (r->jump - r->from) + 1) += (u32)r->from - (u32)place;
        if (r->flag) *(u32 *)(place + (r->flag - r->from)) = game + LOCALE_CHANGED;
        VirtualProtect(place, r->room, old, &old);
        FlushInstructionCache((HANDLE)-1, place, r->room);
    }
}

/*
 * ---- capital ----
 *
 * The game keeps a list of what has happened to each country. To find a country's capital, which it
 * does up to millions of times on some days, it goes through that list from the start until it meets
 * an entry that sets the capital, and most of the time there is none. The list only grows while you
 * play (more than 4000 entries after four years), so this takes longer and longer until the game is
 * started again.
 *
 * capital keeps the last answer for every country. Entries are only ever added to a list, or the whole
 * list is emptied or deleted. So the answer still holds if the list has as many entries as before, and
 * if no list was emptied or deleted since: list_emptied and list_deleted run at the start of the
 * game's two routines for that, and count. When entries were added, only those need a look, if all of
 * them were added at the end. Otherwise capital goes through the whole list the way the game does. It
 * only keeps answers for the game's main thread.
 */
#define CAPITAL          0x10e710
#define EMPTY_LIST       0x1edbc0
#define DELETE_LIST      0x1eda70
#define SETS_CAPITAL     0x2a2
#define ANSWERS          4096                       /* for a few hundred countries; a power of 2 */
#define ANSWERS_SHIFT    20                         /* 32 minus the bits in that */

struct entry
{
    u32 (__thiscall *const *functions)(struct entry *);     /* number 6 tells what kind of entry it is */
    u32 unused[3];
    u32 value;
};

struct node { struct entry *entry; struct node *previous, *next; };

struct country
{
    u8 unused[0x9c0];
    struct node *first, *last;
    u32 entries;
    u8 unused2[0xbe4 - 0x9cc];
    u32 capital;
};

struct answer
{
    const struct country *country;
    const struct node *first, *last;
    u32 entries, list_changes;
    const struct entry *found;                      /* the first entry that sets the capital, or 0 */
};

static struct answer *answers;
static u32 main_thread, countries;
volatile u32 list_changes;
u32 after_emptied, after_deleted;                   /* where the game's two routines go on */
extern u8 list_emptied[], list_deleted[];

static BOOL sets_capital(struct entry *e)
{
    return e->functions[6](e) == SETS_CAPITAL;
}

static __attribute__((noinline)) const struct entry *find_capital(const struct country *c)
{
    const struct node *n = c->first;

    while (n)
    {
        struct entry *e = n->entry;
        n = n->next;
        if (sets_capital(e)) return e;
    }
    return 0;
}

static __attribute__((noinline)) struct answer *new_answer(const struct country *c, u32 slot)
{
    u32 *w = (u32 *)answers, i;

    if (++countries > ANSWERS / 2)                  /* after many loaded games: start again */
    {
        for (i = ANSWERS * sizeof(*answers) / 4; i; i--) *w++ = 0;
        countries = 1;
    }
    answers[slot].country = c;
    answers[slot].entries = ~0u;                    /* no answer yet */
    return &answers[slot];
}

static __attribute__((noinline)) void renew(struct answer *a, const struct country *c)
{
    const struct entry *found = 0;
    const struct node *n;
    u32 added = 0;

    if (a->list_changes == list_changes && a->first == c->first && a->last && !a->found && a->entries < c->entries)
        for (n = a->last->next; n; n = n->next, added++)
            if (!found && sets_capital(n->entry)) found = n->entry;
    if (!added || added != c->entries - a->entries) found = find_capital(c);
    a->first = c->first;
    a->last = c->last;
    a->entries = c->entries;
    a->list_changes = list_changes;
    a->found = found;
}

static u32 WINAPI capital(const struct country *c)
{
    const struct entry *found;
    struct answer *a;
    u32 slot;

    if (__readfsdword(0x24) != main_thread) found = find_capital(c);
    else
    {
        for (slot = (u32)c * 0x9E3779B1u >> ANSWERS_SHIFT; ; slot = (slot + 1) % ANSWERS)
        {
            a = &answers[slot];
            if (a->country == c) break;
            if (!a->country)
            {
                a = new_answer(c, slot);
                break;
            }
        }
        if (a->entries != c->entries || a->list_changes != list_changes
            || a->first != c->first || a->last != c->last) renew(a, c);
        found = a->found;
    }
    return found ? found->value : c->capital;
}

__asm__(
".intel_syntax noprefix\n"
"_list_emptied:\n"
"    lock inc dword ptr [_list_changes]\n"
"    mov eax, [edi+12]\n"                     /* the instructions that the jump to here replaced */
"    test eax, eax\n"
"    jmp dword ptr [_after_emptied]\n"
"_list_deleted:\n"
"    lock inc dword ptr [_list_changes]\n"
"    push ebp\n"
"    mov ebp, esp\n"
"    mov eax, fs:[0]\n"
"    jmp dword ptr [_after_deleted]\n"
".att_syntax\n");

static void faster_capital(void)
{
    static const struct { u32 at, room, sum, relocated; const void *to; } jumps[] =
    {
        { EMPTY_LIST,  65, 0x2745d3b4, 0x39, list_emptied },
        { DELETE_LIST, 11, 0x420deff8, NONE, list_deleted },
        { CAPITAL,     67, 0xefd6d885, NONE, capital },
    };
    u32 old, n;

    for (n = 0; n < 3; n++) if (!original(jumps[n].at, jumps[n].room, jumps[n].sum, jumps[n].relocated)) return;
    answers = VirtualAlloc(0, ANSWERS * sizeof(*answers), 0x3000, 4);
    if (!answers) return;
    main_thread = __readfsdword(0x24);
    after_emptied = game + EMPTY_LIST + 5;
    after_deleted = game + DELETE_LIST + 9;
    for (n = 0; n < 3; n++)
    {
        u8 *place = (u8 *)(game + jumps[n].at);
        if (!VirtualProtect(place, 5, 0x40, &old)) return;
        place[0] = 0xe9;
        *(u32 *)(place + 1) = (u32)jumps[n].to - (u32)(place + 5);
        VirtualProtect(place, 5, old, &old);
        FlushInstructionCache((HANDLE)-1, place, 5);
    }
}

static void faster_memory(void)
{
    /* HeapAlloc comes last: until it is switched, the others only pass everything on */
    static const char *const names[4] = { "HeapFree", "HeapReAlloc", "HeapSize", "HeapAlloc" };
    void *const mine[4] = { my_free, my_realloc, my_size, my_alloc };
    void **const wine[4] = { (void **)&wine_free, (void **)&wine_realloc, (void **)&wine_size, (void **)&wine_alloc };
    u32 *slots[4], old, i;

    for (i = 0; i < 4; i++) if (!(slots[i] = import("kernel32.dll", names[i]))) return;
    process_heap = GetProcessHeap();
    pages = VirtualAlloc(0, PAGES * sizeof(*pages), 0x3000, 4);
    kinds = VirtualAlloc(0, MAX_KINDS * sizeof(*kinds), 0x3000, 4);
    hash = VirtualAlloc(0, HASH_SIZE * sizeof(*hash), 0x3000, 4);
    if (!pages || !kinds || !hash) return;
    for (i = 0; i < 4; i++) *wine[i] = (void *)*slots[i];
    for (i = 0; i < 4; i++)
    {
        if (!VirtualProtect(slots[i], 4, 4, &old)) return;
        *slots[i] = (u32)mine[i];
        VirtualProtect(slots[i], 4, old, &old);
    }
}

#include "trackpad.c"

static BOOL on(const char *name)                    /* unless the variable is set to 0 */
{
    char value[8];
    return !GetEnvironmentVariableA(name, value, sizeof(value)) || value[0] != '0';
}

BOOL WINAPI DllMain(HANDLE self, u32 reason, void *reserved)
{
    u32 pe;

    if (reason != 1 /* DLL_PROCESS_ATTACH */) return 1;
    DisableThreadLibraryCalls(self);
    game = (u32)GetModuleHandleA(0);
    pe = game + *(u32 *)(game + 0x3c);
    if (*(u32 *)(pe + 8) != GAME_TIMESTAMP || *(u32 *)(pe + 0x50) != GAME_IMAGE_SIZE) return 1;
    if (on("VIC2_FAST_MEMORY")) faster_memory();
    if (on("VIC2_FAST_CODE"))
    {
        faster_routines();
        faster_capital();
    }
    if (on("VIC2_TRACKPAD")) trackpad();
    return 1;
}
