#include <QApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLineEdit>
#include <QSaveFile>
#include <QTextEdit>
#include <QTimer>
#include <QVBoxLayout>

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    QWidget window;
    window.setWindowTitle("Doty caret native fixture");
    auto *layout = new QVBoxLayout(&window);
    auto *entry = new QLineEdit;
    auto *secret = new QLineEdit;
    auto *multi = new QTextEdit;
    entry->setPlaceholderText("Normal entry");
    secret->setEchoMode(QLineEdit::Password);
    secret->setPlaceholderText("Protected entry");
    layout->addSpacing(115);
    layout->addWidget(entry);
    layout->addWidget(secret);
    layout->addWidget(multi);

    const auto record = [&] {
        const auto field = app.focusWidget() == entry    ? "entry"
                           : app.focusWidget() == secret ? "secret"
                                                         : "multi";
        QSaveFile file(qEnvironmentVariable("DOTY_CARET_NATIVE_STATE"));
        if (file.open(QIODevice::WriteOnly)) {
            const QJsonObject data{
                {"text", entry->text()},
                {"focus", field},
                {"secretLength", secret->text().size()},
                {"caretY", entry->mapTo(&window, QPoint(0, 0)).y()},
            };
            file.write(QJsonDocument(data).toJson(QJsonDocument::Compact));
            file.commit();
        }
    };
    QObject::connect(entry, &QLineEdit::textChanged, &app, record);
    QObject::connect(secret, &QLineEdit::textChanged, &app, record);
    QObject::connect(&app, &QApplication::focusChanged, &app, record);
    window.show();
    entry->setFocus();
    QTimer::singleShot(0, &app, record);
    return app.exec();
}
