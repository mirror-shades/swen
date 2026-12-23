// The detailed comparison in Qt Quick, with its software renderer: a Rectangle
// with a Text for every box. See race.py for the cases.
#include <QElapsedTimer>
#include <QEventLoop>
#include <QGuiApplication>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QThread>
#include <QTimer>
#include <cstdio>
#include <vector>

static const char *BOX = R"(import QtQuick
Rectangle { width: 60; height: 24
    property alias word: t.text
    Text { id: t; y: 5; color: "white"; textFormat: Text.PlainText; font.family: "sans-serif"; font.pixelSize: 12 } })";

static const char *PANEL = R"(import QtQuick
Rectangle { width: 1280; height: 720; visible: false
    property var lines: []
    Repeater { model: 40; Text { x: 8; y: index * 18; color: Qt.rgba(210 / 255, 210 / 255, 210 / 255, 1); textFormat: Text.PlainText
        font.family: "sans-serif"; font.pixelSize: 14; text: index < lines.length ? lines[index] : "" } } })";

static QString lineOf(int n) { return QString("%1  ").arg(n) + QString("the quick brown fox jumps over the lazy dog while seven wizards quietly mix black jugs of quartz and five boxing sphinxes judge my vow, then pack a box with liquor jugs and waltz for a bad nymph again").mid(n * 7 % 26, 140); }

static QColor colorOf(int i, int step, int alpha) { return QColor((i + step) % 16 * 12, 90, 120, alpha); }

int main(int argc, char **argv) {
    int count = atoi(argv[1]), ms = atoi(argv[2]), seen = qMin(count, 500);
    QQuickWindow::setGraphicsApi(QSGRendererInterface::Software);
    QGuiApplication app(argc, argv);
    QQmlEngine engine;
    QQmlComponent component(&engine);
    component.setData(BOX, QUrl());
    if (component.isError()) qFatal("%s", qPrintable(component.errorString()));
    QQuickWindow w;
    w.setFlags(Qt::FramelessWindowHint);
    w.resize(1280, 720);
    w.setColor(QColor(40, 50, 60));
    bool shown = false;
    int frames = 0;
    QObject::connect(&w, &QQuickWindow::frameSwapped, [&] { shown = true; frames++; });
    auto settle = [&] {
        shown = false;
        while (!shown) app.processEvents(QEventLoop::WaitForMoreEvents);
    };
    auto rest = [&](int ms) {
        QEventLoop loop;
        QTimer::singleShot(ms, &loop, &QEventLoop::quit);
        loop.exec();
    };
    QQuickItem grid(w.contentItem());
    grid.setSize(QSizeF(1280, 720));
    auto make = [&](QQuickItem *in, qreal x, qreal y, QColor c, QString text) {
        auto *b = qobject_cast<QQuickItem *>(component.createWithInitialProperties(
            {{"x", x}, {"y", y}, {"color", c}, {"word", text}, {"parent", QVariant::fromValue(in)}}));
        return b;
    };
    std::vector<QQuickItem *> boxes;
    for (int i = 0; i < count; i++) boxes.push_back(make(&grid, i % 20 * 64, i / 20 * 28, colorOf(i, 0, 255), QString("n %1").arg(i)));
    QQuickItem *dragged = make(w.contentItem(), 0, 0, QColor(220, 160, 40), "drag");
    QQmlComponent panel(&engine);
    panel.setData(PANEL, QUrl());
    if (panel.isError()) qFatal("%s", qPrintable(panel.errorString()));
    auto sheet = [&](QColor c) { return qobject_cast<QQuickItem *>(panel.createWithInitialProperties({{"color", c}, {"parent", QVariant::fromValue(w.contentItem())}})); };
    QQuickItem *cover = sheet(QColor(90, 90, 90)), *log = sheet(QColor(24, 26, 30));
    w.show();
    settle();
    printf("ready\n"); fflush(stdout);
    for (int i = 0; i < 40; i++) { app.processEvents(); QThread::msleep(10); }
    for (int a = 3; a < argc; a++) {
        QString name = argv[a];
        grid.setVisible(true); grid.setOpacity(1);
        cover->setVisible(name == "under");
        log->setVisible(name == "log");
        int pace = name == "tick" ? 16667 : name == "flood" ? 1000 : 0;
        dragged->setPosition(QPointF(0, 0)); grid.setY(1); settle(); grid.setY(0); settle();
        if (name == "log") { grid.setVisible(false); settle(); }
        if (name == "round" || name == "clear") { for (auto *b : boxes) b->setProperty("radius", name == "round" ? 8 : 0); settle(); }
        if (name == "pile") { for (int i = 0; i < 100; i++) { boxes[i]->setProperty("color", colorOf(i, 0, 128)); boxes[i]->setSize(QSizeF(640, 360)); } settle(); }
        QThread::msleep(150);
        printf("start %s\n", argv[a]); fflush(stdout);
        QThread::msleep(50);
        QString out = "end " + name;
        QElapsedTimer all, one;
        frames = 0;
        all.start();
        for (int step = 1; step <= 3 || (all.elapsed() < ms && step <= 200000); step++) {
            one.start();
            if (name == "word" || name == "tick") boxes[step * 7 % seen]->setProperty("word", QString("n %1").arg(1000 + step));
            if (name == "drag" || name == "flood") dragged->setPosition(QPointF(step * 5 % 1200, step * 3 % 680));
            if (name == "scroll") grid.setY(-(step % 100) * 3);
            if (name == "churn") for (int k = 0; k < 20; k++) {
                int i = (step * 20 + k) % seen;
                delete boxes[i];
                boxes[i] = make(&grid, i % 20 * 64, i / 20 * 28, colorOf(i, step, 255), QString("n %1").arg(step));
            }
            if (name == "spread") for (int k = 0; k < 20; k++) { int i = k * seen / 20 + k * 7 % 5; boxes[i]->setProperty("color", colorOf(i, step, 255)); }
            if (name == "tabs") grid.setVisible(step % 2 == 0);
            if (name == "fade") grid.setOpacity((step % 8 + 1) / 10.0);
            if (name == "log") { QStringList l; for (int i = 0; i < 40; i++) l << lineOf(step + i); log->setProperty("lines", l); }
            if (name == "words" || name == "under") for (int i = 0; i < seen; i++) boxes[i]->setProperty("word", QString("n %1").arg(1000 + (i + step) % 1000));
            if (name == "pile") for (int i = 0; i < 100; i++) boxes[i]->setProperty("color", colorOf(i, step, 128));
            if (name == "colours" || name == "round" || name == "clear")
                for (int i = 0; i < count; i++) boxes[i]->setProperty("color", colorOf(i, step, name == "clear" ? 128 : 255));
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
