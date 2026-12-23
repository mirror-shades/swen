// The detailed comparison in Qt Quick, with its software renderer: a Rectangle
// with a Text for every box. See race.py for the cases.
#include <QElapsedTimer>
#include <QGuiApplication>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QThread>
#include <cstdio>
#include <vector>

static const char *BOX = R"(import QtQuick
Rectangle { width: 60; height: 24
    property alias word: t.text
    Text { id: t; y: 5; color: "white"; textFormat: Text.PlainText; font.family: "sans-serif"; font.pixelSize: 12 } })";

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
    QObject::connect(&w, &QQuickWindow::frameSwapped, [&] { shown = true; });
    auto settle = [&] {
        shown = false;
        while (!shown) app.processEvents(QEventLoop::WaitForMoreEvents);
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
    w.show();
    settle();
    printf("ready\n"); fflush(stdout);
    for (int i = 0; i < 40; i++) { app.processEvents(); QThread::msleep(10); }
    for (int a = 3; a < argc; a++) {
        QString name = argv[a];
        dragged->setPosition(QPointF(0, 0)); grid.setY(1); settle(); grid.setY(0); settle();
        if (name == "round" || name == "clear") { for (auto *b : boxes) b->setProperty("radius", name == "round" ? 8 : 0); settle(); }
        if (name == "pile") { for (int i = 0; i < 100; i++) { boxes[i]->setProperty("color", colorOf(i, 0, 128)); boxes[i]->setSize(QSizeF(640, 360)); } settle(); }
        QThread::msleep(150);
        printf("start %s\n", argv[a]); fflush(stdout);
        QThread::msleep(50);
        QString out = "end " + name;
        QElapsedTimer all, one;
        all.start();
        for (int step = 1; step <= 3 || (all.elapsed() < ms && step <= 200000); step++) {
            one.start();
            if (name == "word") boxes[step * 7 % seen]->setProperty("word", QString("n %1").arg(1000 + step));
            if (name == "drag") dragged->setPosition(QPointF(step * 5 % 1200, step * 3 % 680));
            if (name == "scroll") grid.setY(-(step % 100) * 3);
            if (name == "churn") for (int k = 0; k < 20; k++) {
                int i = (step * 20 + k) % seen;
                delete boxes[i];
                boxes[i] = make(&grid, i % 20 * 64, i / 20 * 28, colorOf(i, step, 255), QString("n %1").arg(step));
            }
            if (name == "words") for (int i = 0; i < seen; i++) boxes[i]->setProperty("word", QString("n %1").arg(1000 + (i + step) % 1000));
            if (name == "pile") for (int i = 0; i < 100; i++) boxes[i]->setProperty("color", colorOf(i, step, 128));
            if (name == "colours" || name == "round" || name == "clear")
                for (int i = 0; i < count; i++) boxes[i]->setProperty("color", colorOf(i, step, name == "clear" ? 128 : 255));
            settle();
            out += QString(" %1").arg(one.nsecsElapsed() / 1000);
        }
        printf("%s\n", qPrintable(out)); fflush(stdout);
        QThread::msleep(250);
    }
    fflush(stdout);
    _Exit(0);
}
