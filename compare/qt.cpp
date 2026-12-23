// The comparison interface in Qt 6 Widgets. See run.py for what each part does.
#include <QApplication>
#include <QLabel>
#include <QTimer>
#include <cstdio>
#include <cstdlib>
#include <vector>

static int count_, step_, total, frames;
static bool painted = true, all;
static QWidget *window;
static std::vector<QLabel *> cells;
static QPalette palettes[16];

static void mark(const char *what) { printf("%s %d\n", what, frames); fflush(stdout); }

// A window has been painted and sent once its UpdateRequest is handled.
struct App : QApplication {
    using QApplication::QApplication;
    bool notify(QObject *to, QEvent *e) override {
        bool paint = to == window && e->type() == QEvent::UpdateRequest;
        bool r = QApplication::notify(to, e);
        if (paint && !painted) { painted = true; frames++; }
        return r;
    }
};

int main(int argc, char **argv) {
    count_ = argc > 1 ? atoi(argv[1]) : 100;
    App app(argc, argv);
    QFont font("sans-serif");
    font.setPixelSize(12);
    QWidget w;
    window = &w;
    w.setWindowFlags(Qt::FramelessWindowHint);
    w.resize(1280, 720);
    QPalette back;
    back.setColor(QPalette::Window, QColor(40, 50, 60));
    w.setPalette(back);
    for (int i = 0; i < 16; i++) {
        palettes[i].setColor(QPalette::Window, QColor(i * 12, 90, 120));
        palettes[i].setColor(QPalette::WindowText, Qt::white);
    }
    for (int i = 0; i < count_; i++) {
        auto *l = new QLabel(QString("n %1").arg(i), &w);
        l->setTextFormat(Qt::PlainText);
        l->setFont(font);
        l->setAutoFillBackground(true);
        l->setPalette(palettes[i % 16]);
        l->setGeometry(i % 20 * 64, i / 20 * 28, 60, 24);
        cells.push_back(l);
    }
    w.show();

    QTimer timer;
    timer.setTimerType(Qt::PreciseTimer);
    auto start = [&] {
        step_ = frames = 0;
        total = all ? 10 : 120;
        mark(all ? "all-start" : "one-start");
        timer.start(all ? 33 : 16);
    };
    QObject::connect(&timer, &QTimer::timeout, [&] {
        if (!painted) return;
        if (step_ == total) {
            timer.stop();
            mark(all ? "all-end" : "one-end");
            if (all) { QTimer::singleShot(200, &app, &QCoreApplication::quit); return; }
            all = true;
            QTimer::singleShot(200, start);
            return;
        }
        painted = false;
        if (all) {
            // Pausing updates with setUpdatesEnabled is usual for this, but
            // with 10,000 labels it was over twice as slow.
            for (int i = 0; i < count_; i++) cells[i]->setPalette(palettes[(i + step_ + 1) % 16]);
        } else cells[step_ * 7 % (count_ < 500 ? count_ : 500)]->setText(QString("n %1").arg(1000 + step_));
        step_++;
    });
    QTimer::singleShot(1000, [&] { mark("ready"); QTimer::singleShot(1000, start); });
    return app.exec();
}
