// Guest-only test instrumentation. No event injection outside the test window.
#include <m17n.h>
#include <QtCore/QFile>
#include <QtCore/QCoreApplication>
#include <QtQuick/QQuickItem>
#include <QtGui/QInputMethodEvent>
#include <QtQml/QQmlExtensionPlugin>
#include <QtQuick/QQuickWindow>
#include <array>
#include <algorithm>
#include <chrono>
#include <memory>
#include <mutex>

using namespace std::chrono;
struct Frames {
    std::mutex mutex;
    std::array<steady_clock::time_point, 2048> times;
    steady_clock::time_point start;
    size_t count = 0;
    bool active = false;
    // Only record the eight-second scroll, never accumulate an hour of swaps.
    bool sampling = true;
    steady_clock::time_point segment;

    // One visible preview at a time. An earlier render already in flight
    // cannot acknowledge a new row until the scene graph has synchronized.
    std::array<qint64, 96> latency{};
    size_t published = 0, synced = 0, displayed = 0;
    bool publish(qint64 arrivalUs) {
        std::lock_guard lock(mutex);
        if (!active || published != displayed || published >= latency.size()) return false;
        latency[published++] = arrivalUs;
        return true;
    }
    void sync() {
        std::lock_guard lock(mutex);
        synced = published;
    }
    void swap() {
        std::lock_guard lock(mutex);
        if (!active) return;
        const auto now = steady_clock::now();
        if (sampling && count < times.size()) times[count] = now;
        if (synced > displayed) {
            latency[displayed] = duration_cast<microseconds>(now - start).count() - latency[displayed];
            ++displayed;
        }
        if (sampling) ++count;
    }
};

class ChatProbe : public QObject {
    Q_OBJECT
    std::shared_ptr<Frames> frames = std::make_shared<Frames>();
    QPointer<QQuickWindow> window;
    MInputMethod *im = nullptr;
    MInputContext *ic = nullptr;

    static QString decode(MText *text) {
        unsigned char bytes[128];
        int n = mconv_encode_buffer(Mcoding_utf_8, text, bytes, sizeof(bytes));
        return n > 0 ? QString::fromUtf8(reinterpret_cast<char *>(bytes), n) : QString();
    }
public:
    ChatProbe() {
        M17N_INIT();
        im = minput_open_im(msymbol("vi"), msymbol("telex"), nullptr);
        if (im) ic = minput_create_ic(im, nullptr);
    }
    ~ChatProbe() override {
        if (ic) minput_destroy_ic(ic);
        if (im) minput_close_im(im);
        M17N_FINI();
    }

    Q_INVOKABLE bool begin(QQuickWindow *w) {
        if (!ic || !w || window) return false;
        window = w;
        if (!mode().isEmpty())
            connect(w, &QQuickWindow::afterSynchronizing, this, [f = frames] { f->sync(); }, Qt::DirectConnection);
        connect(w, &QQuickWindow::frameSwapped, this, [f = frames] { f->swap(); }, Qt::DirectConnection);
        std::lock_guard lock(frames->mutex);
        frames->start = steady_clock::now();
        frames->active = true;
        return true;
    }

    Q_INVOKABLE QString mode() const {
        return qEnvironmentVariable("ISLAND_CHAT_MODE");
    }

    Q_INVOKABLE qint64 elapsedUs() const {
        return duration_cast<microseconds>(steady_clock::now() - frames->start).count();
    }

    Q_INVOKABLE bool ready() const {
        std::lock_guard lock(frames->mutex);
        return frames->published == frames->displayed;
    }

    Q_INVOKABLE bool publish(qint64 arrivalUs, QQuickItem *preview, const QString &body) {
        return preview && preview->window() == window && preview->isVisible() &&
               preview->width() > 0 && preview->height() > 0 &&
               preview->property("text").toString() == body && frames->publish(arrivalUs);
    }

    Q_INVOKABLE void startScroll() {
        std::lock_guard lock(frames->mutex);
        frames->count = 0;
        frames->segment = steady_clock::now();
        frames->sampling = true;
    }

    Q_INVOKABLE void endScroll(int index) {
        std::lock_guard lock(frames->mutex);
        frames->sampling = false;
        const auto n = frames->count;
        if (n < 2 || n > frames->times.size()) {
            qWarning("CHAT_FAIL scroll-count");
            return;
        }
        const auto us = [](auto d) { return duration_cast<microseconds>(d).count(); };
        const auto now = steady_clock::now();
        std::array<qint64, 2048> dt;
        for (size_t i = 1; i < n; ++i) dt[i-1] = us(frames->times[i]-frames->times[i-1]);
        std::sort(dt.begin(), dt.begin()+n-1);
        const auto peak = std::max<qint64>({dt[n-2], us(frames->times[0]-frames->segment),
                                           us(now-frames->times[n-1])});
        qWarning().noquote() << "CHAT_SCROLL" << index << n-1 << us(now-frames->segment)
            << dt[(95*(n-1)+99)/100-1] << dt[(99*(n-1)+99)/100-1] << peak;
    }

    // Consume the single displayed preview credit only after a synchronized swap.
    Q_INVOKABLE int consume() {
        std::lock_guard lock(frames->mutex);
        if (frames->published != frames->displayed) return -1;
        if (!frames->published) return 0;
        frames->published = frames->synced = frames->displayed = 0;
        return int(frames->latency[0] / 1000);
    }

    Q_INVOKABLE void reportText() const {
        if (frames->active || frames->displayed != frames->latency.size()) {
            qWarning("CHAT_FAIL latency");
            return;
        }
        for (size_t i = 0; i < frames->displayed; i += 32) {
            QStringList values;
            for (size_t j = i; j < i + 32; ++j)
                values << QString::number(frames->latency[j]);
            qWarning().noquote() << "CHAT_TEXT" << i << values.join(' ');
        }
    }

    Q_INVOKABLE int elapsedMs() const {
        return duration_cast<milliseconds>(steady_clock::now()-frames->start).count();
    }

    Q_INVOKABLE bool typeKey(QQuickItem *item, const QString &letter) {
        if (!ic || !window || !item || item->window() != window || !item->hasActiveFocus() ||
            letter.size() != 1) return false;
        const auto key = msymbol(letter.toLatin1().constData());
        QString commit;
        if (!minput_filter(ic, key, nullptr)) {
            MText *out = mtext();
            int unhandled = minput_lookup(ic, key, nullptr, out);
            commit = decode(out);
            m17n_object_unref(out);
            if (unhandled) commit += letter;
        }
        QInputMethodEvent event(decode(ic->preedit), {});
        event.setCommitString(commit);
        QCoreApplication::sendEvent(item, &event);
        return event.isAccepted();
    }

    Q_INVOKABLE qint64 pssKiB() const {
        qint64 pss = 0;
        QFile smaps("/proc/self/smaps_rollup");
        if (smaps.open(QIODevice::ReadOnly)) {
            for (const auto &line : smaps.readAll().split('\n'))
                if (line.startsWith("Pss:")) pss = line.simplified().split(' ').at(1).toLongLong();
        }
        return pss;
    }

    Q_INVOKABLE void finish() {
        {
            std::lock_guard lock(frames->mutex);
            frames->active = false;
        }
        const auto end = steady_clock::now();
        const auto n = frames->count;
        if (n < 2 || n > frames->times.size()) {
            qWarning("CHAT_FAIL frame-buffer");
            return;
        }
        const auto pss = pssKiB();
        const auto api = window->rendererInterface()->graphicsApi();
        const char *backend = api == QSGRendererInterface::Software ? "software" :
                              api == QSGRendererInterface::OpenGL ? "opengl" : "unknown";
        qWarning().noquote() << "CHAT_SWAPS" << backend << n - 1 << pss
            << duration_cast<microseconds>(frames->times[0]-frames->start).count()
            << duration_cast<microseconds>(end-frames->times[n-1]).count();
        QStringList batch;
        for (size_t i = 1; i < n; i++) {
            batch << QString::number(duration_cast<microseconds>(frames->times[i]-frames->times[i-1]).count());
            if (i % 32 == 0 || i == n - 1) {
                qWarning().noquote() << "CHAT_US" << i - batch.size() << batch.join(' ');
                batch.clear();
            }
        }
    }
};

class Plugin final : public QQmlExtensionPlugin {
    Q_OBJECT
    Q_PLUGIN_METADATA(IID QQmlExtensionInterface_iid)
public:
    void registerTypes(const char *uri) override {
        qmlRegisterType<ChatProbe>(uri, 1, 0, "ChatProbe");
    }
};
#include "chat.moc"
