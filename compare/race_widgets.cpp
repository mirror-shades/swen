// The detailed comparison in Qt Widgets: a widget for every box, which paints
// itself. See race.py for the cases.
#include <QApplication>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QGraphicsOpacityEffect>
#include <QPaintEvent>
#include <QPainter>
#include <QThread>
#include <QTimer>
#include <QWidget>
#include <cstdio>
#include <vector>

static QWidget *window_;
static bool painted;
static int frames;
static QFont *font_;

struct App : QApplication {
    using QApplication::QApplication;
    bool notify(QObject *to, QEvent *e) override {
        bool paint = to == window_ && e->type() == QEvent::UpdateRequest;
        bool r = QApplication::notify(to, e);
        if (paint) { painted = true; frames++; }
        return r;
    }
};

struct Box : QWidget {
    QColor color;
    QString text;
    int radius = 0;
    Box(QWidget *in, QColor c, QString t) : QWidget(in), color(c), text(t) { resize(60, 24); opaque(); }
    // Says when it covers everything behind it, so that need not be painted. Not
    // when the grid is repainted or fades as a whole: Qt would leave the boxes out.
    static inline bool solid = true;
    void opaque() { setAttribute(Qt::WA_OpaquePaintEvent, solid && radius == 0 && color.alpha() == 255); }
    void setColor(QColor c) { if (c.alpha() != color.alpha()) { color = c; opaque(); } color = c; if (each) update(); }
    void setRadius(int r) { radius = r; opaque(); if (each) update(); }
    void setText(QString t) { text = t; if (each) update(); }
    // Many at once: one repaint of the whole grid, or each its own.
    static inline bool each = true;
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        if (radius) {
            p.setRenderHint(QPainter::Antialiasing);
            p.setPen(Qt::NoPen);
            p.setBrush(color);
            p.drawRoundedRect(rect(), radius, radius);
        } else p.fillRect(rect(), color);
        p.setFont(*font_);
        p.setPen(Qt::white);
        p.drawText(QRect(0, 0, 60, 24), Qt::AlignVCenter | Qt::AlignLeft, text);
    }
};

// Covers the window, and says that nothing shows through.
struct Cover : QWidget {
    QColor color;
    Cover(QWidget *in, QColor c) : QWidget(in), color(c) { setAttribute(Qt::WA_OpaquePaintEvent); resize(1280, 720); hide(); }
    void paintEvent(QPaintEvent *e) override { QPainter(this).fillRect(e->rect(), color); }
};

static QString lineOf(int n) { return QString("%1  ").arg(n) + QString("the quick brown fox jumps over the lazy dog while seven wizards quietly mix black jugs of quartz and five boxing sphinxes judge my vow, then pack a box with liquor jugs and waltz for a bad nymph again").mid(n * 7 % 26, 140); }

struct Log : Cover {
    QStringList lines;
    QFont font;
    Log(QWidget *in) : Cover(in, QColor(24, 26, 30)), font("sans-serif") { font.setPixelSize(14); }
    void paintEvent(QPaintEvent *e) override {
        QPainter p(this);
        p.fillRect(e->rect(), color);
        p.setFont(font);
        p.setPen(QColor(210, 210, 210));
        for (int i = 0; i < lines.size(); i++) p.drawText(QRect(8, i * 18, 1272, 18), Qt::AlignLeft | Qt::AlignTop | Qt::TextSingleLine, lines[i]);
    }
};

static QColor colorOf(int i, int step, int alpha) { return QColor((i + step) % 16 * 12, 90, 120, alpha); }

int main(int argc, char **argv) {
    int count = atoi(argv[1]), ms = atoi(argv[2]), seen = qMin(count, 500);
    App app(argc, argv);
    QFont font("sans-serif");
    font.setPixelSize(12);
    font_ = &font;
    QWidget w;
    window_ = &w;
    w.setWindowFlags(Qt::FramelessWindowHint);
    w.resize(1280, 720);
    QPalette back;
    back.setColor(QPalette::Window, QColor(40, 50, 60));
    w.setPalette(back);
    QWidget grid(&w);
    grid.resize(1280, (count + 19) / 20 * 28);
    std::vector<Box *> boxes;
    for (int i = 0; i < count; i++) {
        auto *b = new Box(&grid, colorOf(i, 0, 255), QString("n %1").arg(i));
        b->move(i % 20 * 64, i / 20 * 28);
        boxes.push_back(b);
    }
    Box dragged(&w, QColor(220, 160, 40), "drag");
    Cover cover(&w, QColor(90, 90, 90));
    Log log(&w);
    auto settle = [&] {
        painted = false;
        while (!painted) app.processEvents(QEventLoop::WaitForMoreEvents);
    };
    auto rest = [&](int ms) {
        QEventLoop loop;
        QTimer::singleShot(ms, &loop, &QEventLoop::quit);
        loop.exec();
    };
    w.show();
    settle();
    printf("ready\n"); fflush(stdout);
    for (int i = 0; i < 40; i++) { app.processEvents(); QThread::msleep(10); }
    for (int a = 3; a < argc; a++) {
        QString name = argv[a];
        bool many = name == "words" || name == "under" || name == "colours" || name == "round" || name == "clear" || name == "pile";
        Box::each = !many || qEnvironmentVariableIsSet("EACH");
        grid.setGraphicsEffect(nullptr);
        if (grid.isHidden() != (name == "log")) grid.setVisible(name != "log");
        cover.setVisible(name == "under");
        log.setVisible(name == "log");
        if (Box::solid != (Box::each && name != "fade")) {
            Box::solid = !Box::solid;
            for (auto *b : boxes) b->opaque();
        }
        QGraphicsOpacityEffect *fade = nullptr;
        if (name == "fade") grid.setGraphicsEffect(fade = new QGraphicsOpacityEffect);
        int pace = name == "tick" ? 16667 : name == "flood" ? 1000 : 0;
        grid.move(0, 1); grid.move(0, 0); dragged.move(0, 0); settle();
        if (name == "round" || name == "clear") { for (auto *b : boxes) b->setRadius(name == "round" ? 8 : 0); grid.update(); settle(); }
        if (name == "pile") { for (int i = 0; i < 100; i++) { boxes[i]->setColor(colorOf(i, 0, 128)); boxes[i]->resize(640, 360); } settle(); }
        QThread::msleep(150);
        printf("start %s\n", argv[a]); fflush(stdout);
        QThread::msleep(50);
        QString out = "end " + name;
        QElapsedTimer all, one;
        frames = 0;
        all.start();
        for (int step = 1; step <= 3 || (all.elapsed() < ms && step <= 200000); step++) {
            one.start();
            if (name == "word" || name == "tick") boxes[step * 7 % seen]->setText(QString("n %1").arg(1000 + step));
            if (name == "drag" || name == "flood") dragged.move(step * 5 % 1200, step * 3 % 680);
            if (name == "scroll") grid.move(0, -(step % 100) * 3);
            if (name == "churn") for (int k = 0; k < 20; k++) {
                int i = (step * 20 + k) % seen;
                delete boxes[i];
                auto *b = boxes[i] = new Box(&grid, colorOf(i, step, 255), QString("n %1").arg(step));
                b->move(i % 20 * 64, i / 20 * 28);
                b->show();
            }
            if (name == "spread") for (int k = 0; k < 20; k++) { int i = k * seen / 20 + k * 7 % 5; boxes[i]->setColor(colorOf(i, step, 255)); }
            if (name == "tabs") grid.setVisible(step % 2 == 0);
            if (name == "fade") fade->setOpacity((step % 8 + 1) / 10.0);
            if (name == "log") { log.lines.clear(); for (int i = 0; i < 40; i++) log.lines << lineOf(step + i); log.update(); }
            if (name == "words" || name == "under") for (int i = 0; i < seen; i++) boxes[i]->setText(QString("n %1").arg(1000 + (i + step) % 1000));
            if (name == "pile") for (int i = 0; i < 100; i++) boxes[i]->setColor(colorOf(i, step, 128));
            if (name == "colours" || name == "round" || name == "clear")
                for (int i = 0; i < count; i++) boxes[i]->setColor(colorOf(i, step, name == "clear" ? 128 : 255));
            if (!Box::each) grid.update();
            if (name == "idle") rest(1000);
            else if (name == "flood") app.processEvents();
            else settle();
            out += QString(" %1").arg(one.nsecsElapsed() / 1000);
            qint64 left = qint64(step) * pace - all.nsecsElapsed() / 1000;
            if (pace && left > 0) QThread::usleep(left);
        }
        if (name == "flood") rest(50);
        printf("frames %d\n%s\n", frames, qPrintable(out)); fflush(stdout);
        QThread::msleep(250);
    }
    fflush(stdout);
    _Exit(0);
}
