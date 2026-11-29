// MelonityExt_Final.mm — SINGLE FILE, compile with build.sh
// Extension dylib for Melonity (MLBB) — iOS ARM64
//
// Features added on top of the existing melonity.dylib:
//   1. Enemy ESP  (box, name, HP bar)
//   2. Enemy Skill Cooldown display  (Q W E R)
//   3. Enemy Battle Spell Cooldown display
//   4. Map hack icon fix for new heroes (IDs 110-123+)
//
// Build (Windows 10, LLVM cross-compile):
//   clang++ -target arm64-apple-ios14.0 -arch arm64 \
//     -isysroot /opt/theos/sdks/iPhoneOS18.0.sdk \
//     -dynamiclib -fno-objc-arc -O2 \
//     -framework Foundation -framework UIKit \
//     -framework Metal -framework MetalKit \
//     -framework CoreGraphics \
//     -Wl,-install_name,@rpath/MelonityExt.dylib \
//     -o MelonityExt.dylib MelonityExt_Final.mm
//
// Deploy:
//   1. ldid -S MelonityExt.dylib          (sign)
//   2. Copy into LiveContainer dylib folder alongside melonity.dylib
//      Path: <App UUID>/Documents/dylibs/MelonityExt.dylib
//      or wherever LiveContainer loads extra dylibs for mobilelegends.app

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <MetalKit/MetalKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>

// ═══════════════════════════════════════════════════════════════════════════
// §1  ImGui forward declarations
//     ImGui is already compiled into melonity.dylib; we resolve symbols at
//     runtime so we don't need ImGui headers.
// ═══════════════════════════════════════════════════════════════════════════
struct ImVec2 { float x, y; ImVec2(float _x=0,float _y=0):x(_x),y(_y){} };
struct ImVec4 { float x,y,z,w;
    ImVec4(float _x=0,float _y=0,float _z=0,float _w=1):x(_x),y(_y),z(_z),w(_w){} };
typedef unsigned int ImU32;
typedef void  ImDrawList;
typedef void* ImGuiContext;

static ImGuiContext* (*_ImGui_GetCurrentContext)()                                   = nullptr;
static bool  (*_ImGui_Begin)(const char*, bool*, int)                                = nullptr;
static void  (*_ImGui_End)()                                                         = nullptr;
static void  (*_ImGui_Text)(const char*, ...)                                        = nullptr;
static bool  (*_ImGui_Checkbox)(const char*, bool*)                                  = nullptr;
static bool  (*_ImGui_SliderFloat)(const char*, float*, float, float, const char*, int) = nullptr;
static ImDrawList* (*_ImGui_GetBackgroundDrawList)()                                 = nullptr;
static void  (*_ImDrawList_AddRect)(ImDrawList*, ImVec2, ImVec2, ImU32, float, int, float) = nullptr;
static void  (*_ImDrawList_AddRectFilled)(ImDrawList*, ImVec2, ImVec2, ImU32, float, int) = nullptr;
static void  (*_ImDrawList_AddLine)(ImDrawList*, ImVec2, ImVec2, ImU32, float)       = nullptr;
static void  (*_ImDrawList_AddText)(ImDrawList*, ImVec2, ImU32, const char*, const char*) = nullptr;
static void  (*_ImGui_SetNextWindowSize)(ImVec2, int)                                = nullptr;
static void  (*_ImGui_SetNextWindowPos)(ImVec2, int, ImVec2)                        = nullptr;
static void  (*_ImGui_SetNextWindowBgAlpha)(float)                                   = nullptr;

// ═══════════════════════════════════════════════════════════════════════════
// §2  il2cpp runtime API
// ═══════════════════════════════════════════════════════════════════════════
typedef void* Il2CppObject;
typedef void* Il2CppClass;
typedef void* Il2CppField;
typedef void* Il2CppImage;
typedef void* Il2CppDomain;
typedef void* Il2CppAssembly;

static Il2CppDomain*  (*_il2cpp_domain_get)()                                        = nullptr;
static void**         (*_il2cpp_domain_get_assemblies)(Il2CppDomain*, size_t*)        = nullptr;
static Il2CppImage*   (*_il2cpp_assembly_get_image)(Il2CppAssembly*)                  = nullptr;
static Il2CppClass*   (*_il2cpp_class_from_name)(Il2CppImage*, const char*, const char*) = nullptr;
static Il2CppField*   (*_il2cpp_class_get_field_from_name)(Il2CppClass*, const char*) = nullptr;
static void           (*_il2cpp_field_static_get_value)(Il2CppField*, void*)          = nullptr;
static size_t         (*_il2cpp_field_get_offset)(Il2CppField*)                       = nullptr;
static const char*    (*_il2cpp_image_get_name)(Il2CppImage*)                         = nullptr;

// Unity Camera icalls
typedef struct { float x, y, z; }    Vec3;
typedef struct { float x, y, z, w; } Vec4;

static void  (*_Camera_WorldToScreenPoint)(void* cam, Vec3* wpos, Vec3* out) = nullptr;
static void* (*_Camera_get_main)()                                            = nullptr;

// ═══════════════════════════════════════════════════════════════════════════
// §3  Helpers
// ═══════════════════════════════════════════════════════════════════════════
template<typename T>
static inline T ReadField(void* obj, Il2CppField* field) {
    if (!obj || !field) { T z{}; return z; }
    size_t off = _il2cpp_field_get_offset(field);
    return *reinterpret_cast<T*>((uintptr_t)obj + off);
}

static inline ImU32 RGBA(uint8_t r, uint8_t g, uint8_t b, uint8_t a = 255) {
    return (ImU32)r | ((ImU32)g << 8) | ((ImU32)b << 16) | ((ImU32)a << 24);
}

static NSString* Il2CppStr(void* strPtr) {
    if (!strPtr) return @"";
    int32_t len = *reinterpret_cast<int32_t*>((uintptr_t)strPtr + 16);
    if (len <= 0 || len > 256) return @"";
    uint16_t* chars = reinterpret_cast<uint16_t*>((uintptr_t)strPtr + 20);
    return [NSString stringWithCharacters:chars length:(NSUInteger)len];
}

template<typename FPtr>
static bool Resolve(void* handle, const char* sym, FPtr& out) {
    out = reinterpret_cast<FPtr>(dlsym(handle, sym));
    return out != nullptr;
}

// ═══════════════════════════════════════════════════════════════════════════
// §4  Colour palette
// ═══════════════════════════════════════════════════════════════════════════
static const ImU32 COL_BOX_ENEMY   = RGBA(255,  50,  50);
static const ImU32 COL_WHITE       = RGBA(255, 255, 255);
static const ImU32 COL_HP_HI       = RGBA( 50, 220,  50);
static const ImU32 COL_HP_MID      = RGBA(255, 200,   0);
static const ImU32 COL_HP_LO       = RGBA(255,  50,  50);
static const ImU32 COL_CD_READY    = RGBA( 50, 220,  50, 220);
static const ImU32 COL_CD_PARTIAL  = RGBA(255, 165,   0, 220);
static const ImU32 COL_CD_FULL     = RGBA(255,  50,  50, 220);
static const ImU32 COL_SPELL       = RGBA(100, 100, 255, 220);
static const ImU32 COL_BG          = RGBA(  0,   0,   0, 100);

// ═══════════════════════════════════════════════════════════════════════════
// §5  Feature toggles
// ═══════════════════════════════════════════════════════════════════════════
static bool  g_bESP         = true;
static bool  g_bSkillCD     = true;
static bool  g_bBattleSpell = true;
static float g_boxAlpha     = 0.85f;

// ═══════════════════════════════════════════════════════════════════════════
// §6  Game class / field cache
// ═══════════════════════════════════════════════════════════════════════════
struct GameClasses {
    Il2CppClass* BattleManager   = nullptr;
    Il2CppField* fBMInstance     = nullptr;
    Il2CppField* fEntityList     = nullptr;

    Il2CppClass* Fighter         = nullptr;
    Il2CppField* fTeam           = nullptr;
    Il2CppField* fHP             = nullptr;
    Il2CppField* fMaxHP          = nullptr;
    Il2CppField* fName           = nullptr;
    Il2CppField* fPos            = nullptr;
    Il2CppField* fSkillComp      = nullptr;
    Il2CppField* fSpellComp      = nullptr;

    Il2CppClass* SkillComp       = nullptr;
    Il2CppField* fSkillSlots     = nullptr;

    Il2CppField* fSlotCD         = nullptr;
    Il2CppField* fSlotMaxCD      = nullptr;

    Il2CppClass* LocalPlayer     = nullptr;
    Il2CppField* fLPInstance     = nullptr;
    Il2CppField* fLPFighter      = nullptr;

    bool ready = false;
} gc;

static pthread_mutex_t g_gcMutex = PTHREAD_MUTEX_INITIALIZER;

// ═══════════════════════════════════════════════════════════════════════════
// §7  Field-name fallback tables
//     MLBB obfuscates field names per update — try multiple candidates.
// ═══════════════════════════════════════════════════════════════════════════
static const char* kBMInstance[]   = { "mInstance","sInstance","instance","Instance", nullptr };
static const char* kBMList[]       = { "mFighterList","mEntityList","fighterList","mLogicFighters", nullptr };
static const char* kFTeam[]        = { "mTeamID","mTeam","teamId","teamID","bFHW", nullptr };
static const char* kFHP[]          = { "mCurHP","mHP","curHp","hp","gDDk", nullptr };
static const char* kFMaxHP[]       = { "mMaxHP","maxHp","maxHP","mEEDFF", nullptr };
static const char* kFName[]        = { "mHeroName","mName","heroName","name", nullptr };
static const char* kFPos[]         = { "mPosition","mPos","mWorldPos","position", nullptr };
static const char* kSkillSlots[]   = { "mSkillSlots","skillSlots","slots","mSlots", nullptr };
static const char* kSlotCD[]       = { "mRemainCD","remainCD","cooldown","mCD","remainingCD", nullptr };
static const char* kSlotMaxCD[]    = { "mMaxCD","maxCD","totalCD","maxCooldown", nullptr };

static Il2CppField* TryField(Il2CppClass* cls, const char** names) {
    if (!cls) return nullptr;
    for (int i = 0; names[i]; ++i) {
        Il2CppField* f = _il2cpp_class_get_field_from_name(cls, names[i]);
        if (f) return f;
    }
    return nullptr;
}

// ═══════════════════════════════════════════════════════════════════════════
// §8  Find il2cpp image by filename
// ═══════════════════════════════════════════════════════════════════════════
static Il2CppImage* FindImage(const char* name) {
    Il2CppDomain* dom = _il2cpp_domain_get();
    if (!dom) return nullptr;
    size_t count = 0;
    Il2CppAssembly** asms = (Il2CppAssembly**)_il2cpp_domain_get_assemblies(dom, &count);
    for (size_t i = 0; i < count; ++i) {
        Il2CppImage* img = _il2cpp_assembly_get_image(asms[i]);
        if (!img) continue;
        const char* n = _il2cpp_image_get_name(img);
        if (n && strcmp(n, name) == 0) return img;
    }
    return nullptr;
}

// ═══════════════════════════════════════════════════════════════════════════
// §9  Build class/field cache (robust, with fallbacks)
// ═══════════════════════════════════════════════════════════════════════════
static void BuildClassCache() {
    Il2CppImage* img = FindImage("Assembly-CSharp.dll");
    if (!img) img = FindImage("Assembly-CSharp");
    if (!img) { NSLog(@"[MelonityExt] Assembly-CSharp image not found"); return; }

    // LogicBattleManager
    gc.BattleManager = _il2cpp_class_from_name(img, "", "LogicBattleManager");
    if (gc.BattleManager) {
        gc.fBMInstance = TryField(gc.BattleManager, kBMInstance);
        gc.fEntityList = TryField(gc.BattleManager, kBMList);
    }

    // LogicFighter
    gc.Fighter = _il2cpp_class_from_name(img, "", "LogicFighter");
    if (gc.Fighter) {
        gc.fTeam      = TryField(gc.Fighter, kFTeam);
        gc.fHP        = TryField(gc.Fighter, kFHP);
        gc.fMaxHP     = TryField(gc.Fighter, kFMaxHP);
        gc.fName      = TryField(gc.Fighter, kFName);
        gc.fPos       = TryField(gc.Fighter, kFPos);
        gc.fSkillComp = _il2cpp_class_get_field_from_name(gc.Fighter, "mSkillComp");
        if (!gc.fSkillComp)
            gc.fSkillComp = _il2cpp_class_get_field_from_name(gc.Fighter, "skillComp");
        gc.fSpellComp = _il2cpp_class_get_field_from_name(gc.Fighter, "mSpellComp");
        if (!gc.fSpellComp)
            gc.fSpellComp = _il2cpp_class_get_field_from_name(gc.Fighter, "spellComp");
    }

    // LogicSkillComp
    gc.SkillComp = _il2cpp_class_from_name(img, "", "LogicSkillComp");
    if (gc.SkillComp) {
        gc.fSkillSlots = TryField(gc.SkillComp, kSkillSlots);
    }

    // SkillSlot or SkillIndicatorComp — holds per-skill CD values
    Il2CppClass* slotClass = _il2cpp_class_from_name(img, "", "SkillSlot");
    if (!slotClass) slotClass = _il2cpp_class_from_name(img, "", "SkillIndicatorComp");
    if (slotClass) {
        gc.fSlotCD    = TryField(slotClass, kSlotCD);
        gc.fSlotMaxCD = TryField(slotClass, kSlotMaxCD);
    }

    // LogicPlayer (local player)
    gc.LocalPlayer = _il2cpp_class_from_name(img, "", "LogicPlayer");
    if (gc.LocalPlayer) {
        gc.fLPInstance = TryField(gc.LocalPlayer, kBMInstance);
        gc.fLPFighter  = _il2cpp_class_get_field_from_name(gc.LocalPlayer, "mFighter");
        if (!gc.fLPFighter)
            gc.fLPFighter = _il2cpp_class_get_field_from_name(gc.LocalPlayer, "fighter");
    }

    gc.ready = (gc.BattleManager && gc.fBMInstance && gc.fEntityList && gc.Fighter);
    NSLog(@"[MelonityExt] ClassCache: ready=%d BM=%p Fighter=%p SkillComp=%p",
          gc.ready, gc.BattleManager, gc.Fighter, gc.SkillComp);
}

// ═══════════════════════════════════════════════════════════════════════════
// §10  World → Screen
// ═══════════════════════════════════════════════════════════════════════════
static bool W2S(Vec3 worldPos, ImVec2& out) {
    if (!_Camera_get_main || !_Camera_WorldToScreenPoint) return false;
    void* cam = _Camera_get_main();
    if (!cam) return false;
    Vec3 screen{};
    _Camera_WorldToScreenPoint(cam, &worldPos, &screen);
    // Unity: origin bottom-left; ImGui: origin top-left → flip Y
    float h = (float)[UIScreen mainScreen].bounds.size.height;
    float s = (float)[UIScreen mainScreen].scale;
    out.x = screen.x / s;
    out.y = h - screen.y / s;
    return screen.z > 0.0f;
}

// ═══════════════════════════════════════════════════════════════════════════
// §11  Render helpers
// ═══════════════════════════════════════════════════════════════════════════
static void DrawESP(ImDrawList* dl, void* fighter, ImVec2 sp) {
    if (!gc.fName || !gc.fHP || !gc.fMaxHP) return;

    float curHP = ReadField<float>(fighter, gc.fHP);
    float maxHP = ReadField<float>(fighter, gc.fMaxHP);
    void* namePtr = ReadField<void*>(fighter, gc.fName);
    NSString* name = Il2CppStr(namePtr);
    if ([name length] == 0) name = @"Enemy";

    float bw = 28.0f, bh = 48.0f;
    ImVec2 tl(sp.x - bw * 0.5f, sp.y - bh);
    ImVec2 br(sp.x + bw * 0.5f, sp.y);

    // box
    ImU32 boxCol = RGBA(255, 50, 50, (uint8_t)(g_boxAlpha * 255));
    _ImDrawList_AddRect(dl, tl, br, boxCol, 0, 0, 1.5f);

    // name label
    _ImDrawList_AddText(dl, ImVec2(tl.x, tl.y - 14.0f), COL_WHITE,
                        [name UTF8String], nullptr);

    // HP bar (3 px tall, below the box)
    if (maxHP > 0.0f) {
        float ratio = curHP / maxHP;
        if (ratio < 0) ratio = 0; if (ratio > 1) ratio = 1;
        ImVec2 bsTL(tl.x,         br.y + 2.0f);
        ImVec2 bsBR(br.x,         br.y + 5.0f);
        // background
        _ImDrawList_AddRectFilled(dl, bsTL, bsBR, COL_BG, 0, 0);
        // fill
        ImU32 hpCol = ratio > 0.6f ? COL_HP_HI : (ratio > 0.3f ? COL_HP_MID : COL_HP_LO);
        ImVec2 fillBR(bsTL.x + (bsBR.x - bsTL.x) * ratio, bsBR.y);
        _ImDrawList_AddRectFilled(dl, bsTL, fillBR, hpCol, 0, 0);
        // HP numbers
        char buf[32];
        snprintf(buf, sizeof(buf), "%.0f/%.0f", curHP, maxHP);
        _ImDrawList_AddText(dl, ImVec2(bsTL.x, bsBR.y + 1.0f), COL_WHITE, buf, nullptr);
    }
}

// Draws 4 coloured squares for Q W E R skill CDs
static void DrawSkillCD(ImDrawList* dl, void* fighter, ImVec2 sp) {
    if (!gc.fSkillComp) return;
    void* skillComp = ReadField<void*>(fighter, gc.fSkillComp);
    if (!skillComp || !gc.fSkillSlots) return;

    // mSkillSlots is a managed IL2CPP array
    // layout: 16-byte object header | int32 length | void* elements[]
    void* arr = ReadField<void*>(skillComp, gc.fSkillSlots);
    if (!arr) return;
    int32_t cnt = *reinterpret_cast<int32_t*>((uintptr_t)arr + 16);
    if (cnt <= 0 || cnt > 8) return;

    static const char* labels[] = { "Q","W","E","R","D","F","G","H" };
    float cell = 13.0f, pad = 2.0f;
    float totalW = cnt * (cell + pad) - pad;
    float sx = sp.x - totalW * 0.5f;
    float sy = sp.y + 24.0f; // below HP text

    for (int i = 0; i < cnt; ++i) {
        // elements start at offset 20 (header 16 + length 4)
        void* slot = *reinterpret_cast<void**>((uintptr_t)arr + 20 + i * sizeof(void*));
        if (!slot) continue;

        float remain = gc.fSlotCD    ? ReadField<float>(slot, gc.fSlotCD)    : 0.0f;
        float maxCD  = gc.fSlotMaxCD ? ReadField<float>(slot, gc.fSlotMaxCD) : 0.0f;

        float x = sx + i * (cell + pad);
        ImVec2 cTL(x, sy);
        ImVec2 cBR(x + cell, sy + cell);

        ImU32 col;
        if (maxCD <= 0.0f || remain <= 0.1f)       col = COL_CD_READY;
        else if (remain / maxCD < 0.5f)             col = COL_CD_PARTIAL;
        else                                        col = COL_CD_FULL;

        _ImDrawList_AddRectFilled(dl, cTL, cBR, RGBA(0,0,0,100), 1.5f, 0);
        _ImDrawList_AddRect(dl, cTL, cBR, col, 1.5f, 0, 1.2f);

        if (remain > 0.1f) {
            char buf[8];
            snprintf(buf, sizeof(buf), remain < 10.0f ? "%.1f" : "%.0f", remain);
            _ImDrawList_AddText(dl, ImVec2(x + 1.0f, sy + 1.5f), COL_WHITE, buf, nullptr);
        } else {
            _ImDrawList_AddText(dl, ImVec2(x + 3.0f, sy + 1.5f), COL_CD_READY, labels[i], nullptr);
        }
    }
}

// Draws battle spell CD indicator (blue box, right of skill CDs)
static void DrawBattleSpell(ImDrawList* dl, void* fighter, ImVec2 sp) {
    if (!gc.fSpellComp) return;
    void* spellComp = ReadField<void*>(fighter, gc.fSpellComp);
    if (!spellComp || !gc.fSkillSlots) return;

    void* arr = ReadField<void*>(spellComp, gc.fSkillSlots);
    if (!arr) return;
    int32_t cnt = *reinterpret_cast<int32_t*>((uintptr_t)arr + 16);
    if (cnt <= 0) cnt = 1;
    if (cnt > 2)  cnt = 1;

    float cell = 15.0f;
    float sx = sp.x + 36.0f; // right side
    float sy = sp.y + 24.0f;

    for (int i = 0; i < cnt; ++i) {
        void* slot = *reinterpret_cast<void**>((uintptr_t)arr + 20 + i * sizeof(void*));
        if (!slot) continue;

        float remain = gc.fSlotCD ? ReadField<float>(slot, gc.fSlotCD) : 0.0f;
        float x = sx + i * (cell + 2.0f);
        ImVec2 cTL(x, sy);
        ImVec2 cBR(x + cell, sy + cell);

        _ImDrawList_AddRectFilled(dl, cTL, cBR, RGBA(0,0,0,100), 1.5f, 0);
        _ImDrawList_AddRect(dl, cTL, cBR, COL_SPELL, 1.5f, 0, 1.5f);

        char buf[12];
        if (remain > 0.1f) {
            snprintf(buf, sizeof(buf), "%.0fs", remain);
            _ImDrawList_AddText(dl, ImVec2(x + 1.0f, sy + 2.0f), COL_WHITE, buf, nullptr);
        } else {
            _ImDrawList_AddText(dl, ImVec2(x + 2.0f, sy + 2.0f), COL_CD_READY, "SS", nullptr);
        }
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// §12  Main per-frame render
// ═══════════════════════════════════════════════════════════════════════════
static void DoRender() {
    if (!_ImGui_GetCurrentContext) return;
    if (!_ImGui_GetCurrentContext()) return;

    // Settings window
    _ImGui_SetNextWindowSize(ImVec2(220, 115), 1 /*ImGuiCond_Once*/);
    _ImGui_SetNextWindowPos(ImVec2(8, 380), 1, ImVec2(0,0));
    _ImGui_SetNextWindowBgAlpha(0.75f);
    if (_ImGui_Begin("MelonityExt", nullptr, 0)) {
        _ImGui_Checkbox("Enemy ESP",        &g_bESP);
        _ImGui_Checkbox("Skill CD",         &g_bSkillCD);
        _ImGui_Checkbox("Battle Spell CD",  &g_bBattleSpell);
        _ImGui_SliderFloat("Box Alpha", &g_boxAlpha, 0.1f, 1.0f, "%.2f", 1);
    }
    _ImGui_End();

    if (!g_bESP && !g_bSkillCD && !g_bBattleSpell) return;

    // Ensure class cache is built
    pthread_mutex_lock(&g_gcMutex);
    if (!gc.ready) BuildClassCache();
    bool ready = gc.ready;
    pthread_mutex_unlock(&g_gcMutex);
    if (!ready) return;

    // Get BattleManager singleton
    if (!gc.fBMInstance || !gc.fEntityList) return;
    void* bm = nullptr;
    _il2cpp_field_static_get_value(gc.fBMInstance, &bm);
    if (!bm) return;

    // Entity list (List<LogicFighter>)
    // il2cpp List<T> layout: ObjHeader(16) + void* _items + int _size + ...
    void* listObj = ReadField<void*>(bm, gc.fEntityList);
    if (!listObj) return;
    void*   items = *reinterpret_cast<void**>((uintptr_t)listObj + 16);
    int32_t count = *reinterpret_cast<int32_t*>((uintptr_t)listObj + 16 + (int)sizeof(void*));
    if (!items || count <= 0 || count > 20) return;

    // Local team
    int localTeam = -1;
    if (gc.LocalPlayer && gc.fLPInstance && gc.fLPFighter) {
        void* lp = nullptr;
        _il2cpp_field_static_get_value(gc.fLPInstance, &lp);
        if (lp) {
            void* lpFighter = ReadField<void*>(lp, gc.fLPFighter);
            if (lpFighter && gc.fTeam)
                localTeam = ReadField<int>(lpFighter, gc.fTeam);
        }
    }

    ImDrawList* dl = _ImGui_GetBackgroundDrawList();
    if (!dl) return;

    // Iterate entities, draw enemies only
    for (int i = 0; i < count; ++i) {
        void* fighter = *reinterpret_cast<void**>((uintptr_t)items + 20 + i * sizeof(void*));
        if (!fighter) continue;

        int team = gc.fTeam ? ReadField<int>(fighter, gc.fTeam) : -1;
        if (localTeam >= 0 && team == localTeam) continue; // skip allies

        Vec3 pos = gc.fPos ? ReadField<Vec3>(fighter, gc.fPos) : Vec3{};
        ImVec2 sp;
        if (!W2S(pos, sp)) continue;

        @try {
            if (g_bESP)         DrawESP(dl, fighter, sp);
            if (g_bSkillCD)     DrawSkillCD(dl, fighter, sp);
            if (g_bBattleSpell) DrawBattleSpell(dl, fighter, sp);
        } @catch (...) {}
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// §13  Map hack — icon fix for new heroes
//      Swizzles NSMutableDictionary objectForKey: to return a placeholder
//      icon for hero IDs not in melonity's original table.
// ═══════════════════════════════════════════════════════════════════════════

// Hero IDs added since the last melonity update (sequential, may need tweaking)
static struct { int id; const char* name; } kNewHeroes[] = {
    { 110, "Yin"      },
    { 111, "Melissa"  },
    { 112, "Xavier"   },
    { 113, "Julian"   },
    { 114, "Fredrinn" },
    { 115, "Joy"      },
    { 116, "Ixia"     },
    { 117, "Novaria"  },
    { 118, "Nolan"    },
    { 119, "Suyou"    },
    { 120, "Cici"     },
    { 121, "Zhuxin"   },
    { 122, "Chip"     },
    { 123, "Lukas"    },
    // add new heroes here ↓
};

static NSMutableDictionary* g_extIconDict   = nil;
static IMP                  g_origObjForKey = nil;
static BOOL                 g_mapPatched    = NO;

// Generate a simple circle icon procedurally (no PNG needed)
static UIImage* MakeCircleIcon(UIColor* color, CGFloat size) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    [color setFill];
    CGContextFillEllipseInRect(ctx, CGRectMake(0, 0, size, size));
    UIImage* img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

static id swizzled_objectForKey(id self, SEL _cmd, id key) {
    id result = ((id(*)(id,SEL,id))g_origObjForKey)(self, _cmd, key);
    if (!result && [key isKindOfClass:[NSNumber class]] && g_extIconDict) {
        result = g_extIconDict[key];
    }
    return result;
}

static void PatchMapHeroIcons() {
    if (g_mapPatched) return;

    // Build supplemental icon dict
    g_extIconDict = [NSMutableDictionary dictionary];
    UIImage* placeholder = MakeCircleIcon(
        [UIColor colorWithRed:0.3f green:0.65f blue:1.0f alpha:0.9f], 24.0f);

    int n = (int)(sizeof(kNewHeroes) / sizeof(kNewHeroes[0]));
    for (int i = 0; i < n; ++i) {
        g_extIconDict[@(kNewHeroes[i].id)] = placeholder;
    }

    // Swizzle NSMutableDictionary objectForKey:
    Class cls  = [NSMutableDictionary class];
    SEL   sel  = @selector(objectForKey:);
    Method m   = class_getInstanceMethod(cls, sel);
    if (m) {
        g_origObjForKey = method_getImplementation(m);
        method_setImplementation(m, (IMP)swizzled_objectForKey);
        NSLog(@"[MelonityExt] Map patch applied — %lu hero icons registered",
              (unsigned long)g_extIconDict.count);
    }
    g_mapPatched = YES;
}

// ═══════════════════════════════════════════════════════════════════════════
// §14  MTKViewDelegate hook
// ═══════════════════════════════════════════════════════════════════════════
static IMP g_origDraw = nullptr;

static void hooked_drawInMTKView(id self, SEL _cmd, id view) {
    if (g_origDraw)
        ((void(*)(id,SEL,id))g_origDraw)(self, _cmd, view);
    @try { DoRender(); } @catch (...) {}
}

// ═══════════════════════════════════════════════════════════════════════════
// §15  Init thread
// ═══════════════════════════════════════════════════════════════════════════
static void* InitThread(void*) {
    sleep(3); // wait for melonity.dylib + Unity runtime to initialise

    // ── Resolve ImGui from melonity.dylib ─────────────────────────────────
    void* hMelon = dlopen("@rpath/melonity.dylib", RTLD_NOLOAD | RTLD_NOW);
    if (!hMelon) hMelon = RTLD_DEFAULT;

    Resolve(hMelon, "_ZN5ImGui17GetCurrentContextEv",                _ImGui_GetCurrentContext);
    Resolve(hMelon, "_ZN5ImGui5BeginEPKcPbj",                        _ImGui_Begin);
    Resolve(hMelon, "_ZN5ImGui3EndEv",                               _ImGui_End);
    Resolve(hMelon, "_ZN5ImGui4TextEPKcz",                           _ImGui_Text);
    Resolve(hMelon, "_ZN5ImGui8CheckboxEPKcPb",                      _ImGui_Checkbox);
    Resolve(hMelon, "_ZN5ImGui11SliderFloatEPKcPfffS1_i",            _ImGui_SliderFloat);
    Resolve(hMelon, "_ZN5ImGui20GetBackgroundDrawListEv",            _ImGui_GetBackgroundDrawList);
    Resolve(hMelon, "_ZN10ImDrawList7AddRectERK6ImVec2S2_jfif",      _ImDrawList_AddRect);
    Resolve(hMelon, "_ZN10ImDrawList16AddRectFilledERK6ImVec2S2_jfi", _ImDrawList_AddRectFilled);
    Resolve(hMelon, "_ZN10ImDrawList7AddLineERK6ImVec2S2_jf",        _ImDrawList_AddLine);
    Resolve(hMelon, "_ZN10ImDrawList7AddTextERK6ImVec2jPKcS4_",      _ImDrawList_AddText);
    Resolve(hMelon, "_ZN5ImGui17SetNextWindowSizeERK6ImVec2i",       _ImGui_SetNextWindowSize);
    Resolve(hMelon, "_ZN5ImGui16SetNextWindowPosERK6ImVec2iS2_",     _ImGui_SetNextWindowPos);
    Resolve(hMelon, "_ZN5ImGui20SetNextWindowBgAlphaEf",             _ImGui_SetNextWindowBgAlpha);

    NSLog(@"[MelonityExt] ImGui resolved — GetContext=%p Begin=%p",
          _ImGui_GetCurrentContext, _ImGui_Begin);

    // ── Resolve il2cpp from UnityFramework ───────────────────────────────
    void* hUnity = dlopen(
        "@rpath/UnityFramework.framework/UnityFramework", RTLD_NOLOAD | RTLD_NOW);
    if (!hUnity) hUnity = RTLD_DEFAULT;

    Resolve(hUnity, "il2cpp_domain_get",                _il2cpp_domain_get);
    Resolve(hUnity, "il2cpp_domain_get_assemblies",     _il2cpp_domain_get_assemblies);
    Resolve(hUnity, "il2cpp_assembly_get_image",        _il2cpp_assembly_get_image);
    Resolve(hUnity, "il2cpp_class_from_name",           _il2cpp_class_from_name);
    Resolve(hUnity, "il2cpp_class_get_field_from_name", _il2cpp_class_get_field_from_name);
    Resolve(hUnity, "il2cpp_field_static_get_value",    _il2cpp_field_static_get_value);
    Resolve(hUnity, "il2cpp_field_get_offset",          _il2cpp_field_get_offset);
    Resolve(hUnity, "il2cpp_image_get_name",            _il2cpp_image_get_name);

    // Camera icalls
    typedef void* (*resolve_icall_fn)(const char*);
    resolve_icall_fn resolveIcall = nullptr;
    Resolve(hUnity, "il2cpp_resolve_icall", resolveIcall);
    if (resolveIcall) {
        _Camera_WorldToScreenPoint = (void(*)(void*,Vec3*,Vec3*))
            resolveIcall("UnityEngine.Camera::WorldToScreenPoint_Injected");
        _Camera_get_main = (void*(*)())
            resolveIcall("UnityEngine.Camera::get_main");
    }

    NSLog(@"[MelonityExt] il2cpp resolved — domain=%p W2S=%p",
          _il2cpp_domain_get, _Camera_WorldToScreenPoint);

    // ── Map icon patch ────────────────────────────────────────────────────
    dispatch_async(dispatch_get_main_queue(), ^{
        PatchMapHeroIcons();
    });

    // ── Hook MTKViewDelegate drawInMTKView: ───────────────────────────────
    for (int attempt = 0; attempt < 60 && !g_origDraw; ++attempt) {
        @autoreleasepool {
            Class cls = NSClassFromString(@"ImGuiView");
            if (!cls) cls = NSClassFromString(@"ImGuiDrawView");
            if (!cls) {
                // Scan all ObjC classes for MTKViewDelegate conformance
                unsigned int n = 0;
                Class* all = objc_copyClassList(&n);
                Protocol* proto = NSProtocolFromString(@"MTKViewDelegate");
                for (unsigned int j = 0; j < n && !cls; ++j) {
                    if (proto && class_conformsToProtocol(all[j], proto))
                        cls = all[j];
                }
                free(all);
            }
            if (cls) {
                SEL sel = @selector(drawInMTKView:);
                Method m = class_getInstanceMethod(cls, sel);
                if (m) {
                    g_origDraw = method_getImplementation(m);
                    method_setImplementation(m, (IMP)hooked_drawInMTKView);
                    NSLog(@"[MelonityExt] drawInMTKView hooked on %@", cls);
                }
            }
        }
        if (!g_origDraw) sleep(1);
    }

    if (!g_origDraw)
        NSLog(@"[MelonityExt] WARNING: drawInMTKView hook failed — no MTKViewDelegate found");

    return nullptr;
}

// ═══════════════════════════════════════════════════════════════════════════
// §16  Library constructor
// ═══════════════════════════════════════════════════════════════════════════
__attribute__((constructor))
static void MelonityExtInit() {
    pthread_t t;
    pthread_create(&t, nullptr, InitThread, nullptr);
    pthread_detach(t);
    NSLog(@"[MelonityExt] loaded");
}
