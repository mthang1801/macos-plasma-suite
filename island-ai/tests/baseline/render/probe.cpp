// Instrumentation for the disposable guest only. Never installed with Island.
#include <QtQuick/QQuickWindow>
#include <QtQml/QQmlExtensionPlugin>
#include <QtGui/QPlatformSurfaceEvent>
#include <QtCore/QThread>
#include <array>
#include <atomic>
#include <chrono>
#include <memory>

using namespace std::chrono;
static auto nowUs() {
    return duration_cast<microseconds>(steady_clock::now().time_since_epoch()).count();
}

enum Stage { Surface, Show, Expose, Graph, Sync, Synced, Render, Rendered, Swap, Delivery, Count };

struct Sample {
    std::array<std::atomic<qint64>, Count> times{};
    std::atomic<bool> inlineSwap{false};
    std::atomic<qint64> origin{0};

    void mark(Stage stage) {
        const auto start = origin.load();
        if (!start || times[stage].load()) return;
        times[stage].store(nowUs() - start + 1);
    }
};

class RenderProbe : public QObject {
    Q_OBJECT
    std::shared_ptr<Sample> sample = std::make_shared<Sample>();
    QPointer<QQuickWindow> window;

    bool eventFilter(QObject *object, QEvent *event) override {
        if (object == window) {
            if (event->type() == QEvent::PlatformSurface &&
                static_cast<QPlatformSurfaceEvent *>(event)->surfaceEventType() == QPlatformSurfaceEvent::SurfaceCreated)
                sample->mark(Surface);
            if (event->type() == QEvent::Show) sample->mark(Show);
            if (event->type() == QEvent::Expose) sample->mark(Expose);
        }
        return false;
    }

public:
    Q_INVOKABLE void begin(QQuickWindow *w) {
        if (!window) {
            window = w;
            w->installEventFilter(this);
            // No QML objects, logging or allocations in the render-thread callbacks.
            auto observe = [&](auto signal, Stage stage) {
                connect(w, signal, this, [s = sample, stage] { s->mark(stage); }, Qt::DirectConnection);
            };
            observe(&QQuickWindow::sceneGraphInitialized, Graph);
            observe(&QQuickWindow::beforeSynchronizing, Sync);
            observe(&QQuickWindow::afterSynchronizing, Synced);
            observe(&QQuickWindow::beforeRendering, Render);
            observe(&QQuickWindow::afterRendering, Rendered);
            connect(w, &QQuickWindow::frameSwapped, this, [s = sample, gui = thread()] {
                if (!s->origin.load() || s->times[Swap].load()) return;
                s->mark(Swap);
                s->inlineSwap.store(QThread::currentThread() == gui && s->times[Delivery].load() != 0);
            }, Qt::DirectConnection);
        }
        sample->inlineSwap.store(false);
        for (auto &value : sample->times) value.store(0);
        sample->origin.store(nowUs());
    }
    Q_INVOKABLE void delivered() { sample->mark(Delivery); }

    Q_INVOKABLE QString finish() {
        sample->origin.store(0);
        QString api = "unknown";
        switch (window->rendererInterface()->graphicsApi()) {
        case QSGRendererInterface::OpenGL: api = "opengl"; break;
        case QSGRendererInterface::Vulkan: api = "vulkan"; break;
        case QSGRendererInterface::Software: api = "software"; break;
        default: break;
        }
        QStringList fields{QString::fromLatin1(qVersion()), api};
        for (const auto &value : sample->times) fields << QString::number(value.load() - 1);
        if (sample->inlineSwap.load()) fields << "inline";
        return fields.join(' ');
    }
};

class ProbePlugin final : public QQmlExtensionPlugin {
    Q_OBJECT
    Q_PLUGIN_METADATA(IID QQmlExtensionInterface_iid)
public:
    void registerTypes(const char *uri) override {
        qmlRegisterType<RenderProbe>(uri, 1, 0, "RenderProbe");
    }
};
#include "probe.moc"
