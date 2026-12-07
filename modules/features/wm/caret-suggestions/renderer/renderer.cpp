#include "renderer.hpp"

#include <QJsonDocument>
#include <QJsonObject>
#include <QQuickRenderTarget>
#include <QtEndian>

namespace {
constexpr int maximumMessage = 4096;
constexpr int maximumWidth = 2048;
constexpr int frameHeaderSize = 24;
} // namespace

CaretRenderer::CaretRenderer(QObject *parent) : QObject(parent) {
    const auto socket = qEnvironmentVariable("APOS_CARET_RENDER_SOCKET");
    if (socket.isEmpty()) {
        qWarning("APOS_CARET_RENDER_SOCKET is required");
        return;
    }

    m_socket.setReadBufferSize(maximumMessage);
    connect(&m_socket, &QLocalSocket::readyRead, this, &CaretRenderer::receive);
    connect(&m_socket, &QLocalSocket::errorOccurred, this, [this] {
        qWarning() << "Caret renderer socket:" << m_socket.errorString();
        QCoreApplication::exit(1);
    });
    connect(&m_socket, &QLocalSocket::disconnected, this,
            [] { QCoreApplication::quit(); });
    m_window.setColor(Qt::transparent);
    m_socket.connectToServer(socket);
}

CaretRenderer::~CaretRenderer() {
    m_window.setRenderTarget({});
    m_control.invalidate();
}

void CaretRenderer::setContent(QQuickItem *item) {
    if (m_content == item)
        return;
    if (m_content)
        m_content->setParentItem(nullptr);
    m_content = item;
    if (m_content)
        m_content->setParentItem(m_window.contentItem());
    emit contentChanged();
    if (!m_view.isEmpty())
        draw();
}

void CaretRenderer::receive() {
    QJsonObject latest;
    while (m_socket.canReadLine()) {
        auto document =
            QJsonDocument::fromJson(m_socket.readLine(maximumMessage));
        if (!document.isObject()) {
            m_socket.abort();
            return;
        }
        latest = document.object();
    }
    if (m_socket.bytesAvailable() >= maximumMessage) {
        m_socket.abort();
        return;
    }
    if (latest.isEmpty())
        return;

    m_view = latest.toVariantMap();
    emit viewChanged();
    draw();
}

void CaretRenderer::requestRepaint() {
    QMetaObject::invokeMethod(this, &CaretRenderer::draw, Qt::QueuedConnection);
}

void CaretRenderer::draw() {
    if (!m_content)
        return;
    const auto revision = m_view.value("revision").toULongLong();
    const auto scale = m_view.value("scale").toInt();
    const auto height = m_view.value("height").toInt();
    const auto widths = m_content->property("slotWidths").toList();
    if (widths.size() != 3)
        return;
    const auto left = widths[0].toInt();
    const auto middle = widths[1].toInt();
    const auto right = widths[2].toInt();
    const auto width = left + middle + right;
    if (revision == 0 || scale < 1 || scale > 4 || left <= 0 || middle <= 0 ||
        right <= 0 || width > maximumWidth || height < 1 || height > 128)
        return;
    if (m_window.rendererInterface()->graphicsApi() !=
        QSGRendererInterface::Software) {
        qWarning("The caret renderer must run with QT_QUICK_BACKEND=software");
        QCoreApplication::exit(1);
        return;
    }
    if (m_image.size() != QSize(width * scale, height * scale)) {
        m_window.resize(width, height);
        m_image = QImage(width * scale, height * scale,
                         QImage::Format_ARGB32_Premultiplied);
        m_image.fill(Qt::transparent);
        auto target = QQuickRenderTarget::fromPaintDevice(&m_image);
        target.setDevicePixelRatio(scale);
        m_window.setRenderTarget(target);
    }

    m_control.polishItems();
    m_control.sync();
    m_control.render();

    QByteArray frame(frameHeaderSize + m_image.sizeInBytes(),
                     Qt::Uninitialized);
    qToLittleEndian<quint64>(revision, frame.data());
    qToLittleEndian<qint32>(m_image.width(), frame.data() + 8);
    qToLittleEndian<qint32>(m_image.height(), frame.data() + 12);
    qToLittleEndian<qint32>(left, frame.data() + 16);
    qToLittleEndian<qint32>(left + middle, frame.data() + 20);
    memcpy(frame.data() + frameHeaderSize, m_image.constBits(),
           m_image.sizeInBytes());
    m_socket.write(frame);
}
