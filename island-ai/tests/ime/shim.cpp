// Hand-declared Qt symbols and layouts for Qt 6.10.x on Linux x86-64.
// Tested with 6.10.3. Recheck the ABI before using another Qt series.
#include <sstream>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <thread>
#include <unistd.h>

struct Raw {
    void *owner;
    void *data;
    long size;
};

struct Variant {
    char bytes[32];
    ~Variant() {} // The nontrivial return type uses Qt's hidden result argument.
};

struct Attribute {
    int type, start, length, pad;
    alignas(8) char value[32];
};
static_assert(sizeof(Attribute) == 48 && sizeof(Raw) == 24);

extern "C" {
void *focusObject() asm("_ZN15QGuiApplication11focusObjectEv");
void postEvent(void *, void *, int) asm("_ZN16QCoreApplication9postEventEP7QObjectP6QEventi");
void makeEvent(void *, const Raw *, const Raw *)
    asm("_ZN17QInputMethodEventC1ERK7QStringRK5QListINS_9AttributeEE");
void setCommit(void *, const Raw *, int, int)
    asm("_ZN17QInputMethodEvent15setCommitStringERK7QStringii");
void makeFormat(void *) asm("_ZN15QTextCharFormatC1Ev");
Variant asVariant(const void *) asm("_ZNK11QTextFormatcv8QVariantEv");
}

// Qt borrows the buffers when the array owner is null.
struct Payload {
    std::u16string preedit, commit;
    Attribute attributes[2]{};
};

// Match the UTF-16 offsets used by both QML and QInputMethodEvent.
static std::u16string units(const std::string &text) {
    std::istringstream stream(text);
    std::u16string result;
    for (unsigned unit; stream >> unit;)
        result.push_back(char16_t(unit));
    return result;
}

static void watch(std::string directory, bool cursor) {
    std::deque<Payload> storage;
    alignas(16) char format[64]{};
    void *editor = nullptr;
    for (int i = 1;; ++i) {
        const auto path = directory + "/" + std::to_string(i);
        char line[512];
        size_t n;
        do {
            usleep(1000);
            n = 0;
            if (auto *file = fopen(path.c_str(), "r")) {
                n = fread(line, 1, sizeof line, file);
                fclose(file);
            }
        } while (!n || line[n - 1] != '\n');

        const std::string command(line, n - 1);
        const auto sep = command.find('|');
        if (sep == std::string::npos || sep == 0)
            return;
        if (i == 1)
            makeFormat(format);
        if (command.front() == '+')
            editor = focusObject();
        if (!editor)
            continue;

        auto &p = storage.emplace_back();
        p.preedit = units(command.substr(1, sep - 1));
        p.commit = units(command.substr(sep + 1));
        Raw pre{nullptr, p.preedit.data(), long(p.preedit.size())};
        Raw commit{nullptr, p.commit.data(), long(p.commit.size())};

        int count = 0;
        if (cursor) {
            auto &caret = p.attributes[count++];
            caret.type = 1;
            caret.start = int(pre.size);
            caret.length = 1;
            caret.value[24] = 2; // Null QVariant.
        }
        // text-input-v3 includes TextFormat even on an empty preedit.
        auto &style = p.attributes[count++];
        style.length = int(pre.size);
        const auto value = asVariant(format);
        memcpy(style.value, value.bytes, sizeof style.value);
        Raw list{nullptr, p.attributes, count};
        auto *event = ::operator new(512);
        memset(event, 0, 512);
        makeEvent(event, &pre, &list);
        if (commit.size)
            setCommit(event, &commit, 0, 0);
        postEvent(editor, event, 0);
    }
}

__attribute__((constructor)) static void start() {
    if (const char *directory = getenv("IME_DIR")) {
        std::thread(watch, std::string(directory), getenv("IME_CURSOR") != nullptr).detach();
        unsetenv("IME_DIR");
    }
}
