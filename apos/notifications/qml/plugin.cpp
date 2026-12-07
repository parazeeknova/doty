#include <QByteArray>
#include <QDesktopServices>
#include <QJSEngine>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonValue>
#include <QObject>
#include <QQmlEngine>
#include <QQmlExtensionPlugin>
#include <QUrl>

#include <memory>

extern "C" char *apos_notification_call(const char *operation,
                                        const char *arguments);
extern "C" void apos_notification_free(char *result);

class NotificationHelpers : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariant limits READ limits CONSTANT)

  public:
    using QObject::QObject;

    QVariant limits() const {
        static const auto values = invoke(QStringLiteral("limits"), {});
        return values;
    }

    Q_INVOKABLE QVariant invoke(const QString &operation,
                                const QVariantList &arguments) const {
        const auto name = operation.toUtf8();
        const auto input = QJsonDocument(QJsonArray::fromVariantList(arguments))
                               .toJson(QJsonDocument::Compact);
        const std::unique_ptr<char, decltype(&apos_notification_free)> output(
            apos_notification_call(name.constData(), input.constData()),
            &apos_notification_free);
        if (!output)
            return {};
        return QJsonValue::fromJson(QByteArrayView(output.get())).toVariant();
    }

    Q_INVOKABLE bool openExternalUrl(const QVariant &value) const {
        const auto safe =
            invoke(QStringLiteral("externalUrl"), {value}).toString();
        return !safe.isEmpty() && QDesktopServices::openUrl(QUrl(safe));
    }
};

class NotificationPlugin : public QQmlExtensionPlugin {
    Q_OBJECT
    Q_PLUGIN_METADATA(IID QQmlExtensionInterface_iid)

  public:
    void registerTypes(const char *uri) override {
        qmlRegisterSingletonType<NotificationHelpers>(
            uri, 1, 0, "NotificationHelpers",
            [](QQmlEngine *, QJSEngine *) -> QObject * {
                return new NotificationHelpers;
            });
    }
};

#include "plugin.moc"
