#pragma once

#include <QImage>
#include <QLocalSocket>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickRenderControl>
#include <QQuickWindow>
#include <QVariantMap>

class CaretRenderer : public QObject {
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(
        QQuickItem *content READ content WRITE setContent NOTIFY contentChanged)
    Q_PROPERTY(QVariantMap view READ view NOTIFY viewChanged)

  public:
    explicit CaretRenderer(QObject *parent = nullptr);
    ~CaretRenderer() override;
    QQuickItem *content() const { return m_content; }
    void setContent(QQuickItem *item);
    QVariantMap view() const { return m_view; }
    Q_INVOKABLE void requestRepaint();

  signals:
    void contentChanged();
    void viewChanged();

  private:
    void receive();
    void draw();

    QLocalSocket m_socket;
    QQuickRenderControl m_control;
    QQuickWindow m_window{&m_control};
    QQuickItem *m_content = nullptr;
    QVariantMap m_view;
    QImage m_image;
};
