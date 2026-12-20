#pragma once
#include <QFileInfo>
#include <QSaveFile>
#include <QTemporaryDir>
#include <filesystem>
#include <optional>

namespace HistoryStorage {
inline const QByteArray clearIntent("clear-history-v1\n");
inline QString markerPath(const QString &workspace) { return workspace + ".clear-history"; }

enum class ClearMarker { None, Pending, Unreadable };
inline ClearMarker clearMarker(const QString &workspace) {
    QFile marker(markerPath(workspace));
    const QFileInfo info(marker);
    if (info.isSymLink() || !info.isFile() || info.size() != clearIntent.size()) return ClearMarker::None;
    if (!marker.open(QIODevice::ReadOnly)) return ClearMarker::Unreadable;
    const auto bytes = marker.read(clearIntent.size() + 1);
    if (marker.error() != QFileDevice::NoError) return ClearMarker::Unreadable;
    return bytes == clearIntent ? ClearMarker::Pending : ClearMarker::None;
}

// Remove the pre-clear workspace copy before releasing the intent, including after a crash.
inline bool finishClear(const QString &workspace) {
    const auto marker = markerPath(workspace), original = marker + ".original";
    if (QFileInfo::exists(original) && !QFile::remove(original)) return false;
    return QFile::remove(marker);
}

// Both snapshots have already been staged. A failed second rename must restore
// the exact workspace file (or its absence), even when the live draft is newer.
inline QString commit(QSaveFile &workspace, QSaveFile &transcripts, bool clearHistory = false) {
    const QFileInfo destination(workspace.fileName());
    std::optional<QTemporaryDir> rollback;
    QString original;
    if (clearHistory) {
        const auto path = markerPath(workspace.fileName());
        original = path + ".original";
        QSaveFile marker(path);
        if (QFileInfo(path).isSymLink() || QFileInfo(original).exists() || QFileInfo(original).isSymLink() ||
            !marker.open(QIODevice::WriteOnly) || marker.write(clearIntent) != clearIntent.size() || !marker.commit())
            return QStringLiteral("storageError");
    } else if (destination.exists()) {
        rollback.emplace(workspace.fileName() + ".rollback-XXXXXX");
        if (!rollback->isValid()) return QStringLiteral("storageError");
        original = rollback->filePath("original");
    }

    QString error;
    const bool existed = destination.exists();
    if ((existed && (destination.size() > 134217728 || !QFile::copy(workspace.fileName(), original))) || !workspace.commit()) {
        error = QStringLiteral("storageError");
    } else if (!transcripts.commit()) {
        if (existed) {
            std::error_code failure;
            std::filesystem::rename(QFileInfo(original).filesystemFilePath(), destination.filesystemFilePath(), failure);
            if (failure) {
                if (rollback) rollback->setAutoRemove(false);
                return QStringLiteral("storageLoadError");
            }
        } else if (!QFile::remove(destination.filePath())) {
            return QStringLiteral("storageLoadError");
        }
        error = QStringLiteral("interpretStorageError");
    }
    if (clearHistory && !finishClear(workspace.fileName())) return QStringLiteral("storageLoadError");
    return error;
}
}
