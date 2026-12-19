#pragma once
#include "NativeAudio.h"
#include "SpeakerTurns.h"
#include "VoiceGate.h"
#include "LocalProvider.h"
#include "AudioCapture.h"
#include <QAudioSource>
#include <QAudioFormat>
#include <QTemporaryDir>
#include <QElapsedTimer>
#include <QVariantList>
#include <QQueue>
#include <QPointer>
#include <functional>

class QSaveFile;

class Interpretation final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList inputs READ inputs NOTIFY changed)
    Q_PROPERTY(QVariantList sessions READ sessions NOTIFY changed)
    Q_PROPERTY(QVariantMap current READ current NOTIFY changed)
    Q_PROPERTY(QString speakingSource READ speakingSource NOTIFY playbackChanged)
    Q_PROPERTY(bool preparing READ preparing NOTIFY playbackChanged)
    Q_PROPERTY(bool listening READ listening NOTIFY changed)
    Q_PROPERTY(bool busy READ busy NOTIFY changed)
    // An analysis is being written (Interpret-Summary "Đang tổng hợp…"); cancelSummary stops only it.
    Q_PROPERTY(QString summaryModel READ summaryModel NOTIFY changed)
    Q_PROPERTY(bool summarizing READ summarizing NOTIFY changed)
    // The transcript store could not be read; writes stay blocked until reload() succeeds.
    Q_PROPERTY(bool blocked READ blocked NOTIFY changed)
    Q_PROPERTY(double level READ level NOTIFY changed)
    Q_PROPERTY(QString error READ error NOTIFY changed)
public:
    explicit Interpretation(QObject *parent = nullptr, const QString &workspaceFile = {});
    ~Interpretation() override;
    static bool validateArchive(const QVariantList &sessions);
    // A joint operation receives the staged transcript and commits it with the workspace.
    using ArchiveCommit = std::function<bool(QSaveFile &)>;
    bool importArchive(const QVariantList &sessions, const ArchiveCommit &commit = {});
    QVariantList inputs() const { return m_audioCapture.inputs(); }
    QVariantList sessions() const { return m_sessions; }
    QVariantMap current() const;
    bool listening() const { return m_listening; }
    bool busy() const { return m_listening || m_starting || !m_active.isEmpty() || summarizing(); }
    double level() const { return m_level; }
    QString error() const { return m_error; }
    Q_INVOKABLE void start(const QString &model, const QString &provider, const QString &source, const QString &target, const QString &locale, const QString &captureMode = "microphone", const QString &deviceID = {});
    Q_INVOKABLE void renameSpeaker(const QString &label, const QString &name);
    Q_INVOKABLE void stop();
    Q_INVOKABLE void cancel();
    Q_INVOKABLE void deleteSession(const QString &id);
    /// Undo of deleteSession: the session returns in its chronological place and is selected.
    Q_INVOKABLE void restoreSession(const QVariantMap &session);
    Q_INVOKABLE void cancelSummary();
    bool summarizing() const { return !m_summaryModel.isEmpty(); }
    QString summaryModel() const { return m_summaryModel; }
    bool blocked() const { return m_blocked; }
    QString storageFile() const { return m_file; }
    Q_INVOKABLE void reload();
    bool clearAll(const ArchiveCommit &commit = {});
    Q_INVOKABLE void select(const QString &id);
    // A fresh, empty transcript; the next start creates the session.
    Q_INVOKABLE void clearSelection() { if (busy()) return; silence(); m_selected.clear(); emit changed(); }
    Q_INVOKABLE void summarize(const QString &kind = "summary", const QString &model = {});
    // One instruction per analysis, so the summary does not repeat the other three (as Swift summaryPrompt).
    static QString summaryPrompt(const QString &kind, const QString &target);
    Q_INVOKABLE void retry(const QString &id);
    /// `translatedOnly` drops the original lines ("Chỉ bản dịch"), as Swift export(srt:translatedOnly:).
    Q_INVOKABLE QString exportText(bool srt = false, bool translatedOnly = false) const;
    Q_INVOKABLE void exportFile(const QUrl &url, bool srt, bool translatedOnly = false);
    QString speakingSource() const { return m_audio.speakingSource(); }
    bool preparing() const { return m_audio.preparing(); }
    Q_INVOKABLE void speak(const QString &text, const QString &source = {});
    void configureVoice(const QString &provider, const QString &voice, double rate = 1) { m_audio.configureVoice(provider, voice, rate); }
    Q_INVOKABLE void silence() { m_audio.silence(); }
    void setAvailableModels(const QStringList &models) { m_audio.setAvailableModels(models); }
signals:
    void storageReloaded();
    void playbackChanged();
    void changed();
    void failed(const QString &code);
private:
    void fail(const QString &code) { m_error = code; emit failed(code); }
    SpeakerTurns m_turns;
    QVariantList m_sessions;
    QString m_summaryKind = "summary";
    QString m_summaryModel;
    QString m_selected, m_file, m_workspaceFile, m_error, m_active, m_attempt, m_summaryID;
    bool m_listening = false, m_starting = false, m_blocked = false;
    double m_level = 0;
    quint64 m_generation = 0;
    AudioCapture m_audioCapture;
    QString m_captureMode = "microphone", m_deviceID;
    QAudioFormat m_format;
    QByteArray m_pending, m_clip, m_preroll;
    qint64 m_totalFrames = 0, m_clipStart = 0;
    VoiceGate m_gate;
    bool m_heard = false;
    NativeAudio m_audio;
    LocalProvider m_provider;
    QTemporaryDir m_directory;
    QQueue<QPair<QString, QString>> m_queue;
    void beginCapture();
    void consume(const QByteArray &data);
    void finishClip();
    void processNext();
    void translate(const QString &id, const QString &original);
    void finish(const QString &status, const QString &error = {});
    void updateSegment(const QString &id, const QVariantMap &fields, const QString &chunk = {});
    bool persist() { return persist(m_sessions, {}); }
    bool persist(const QVariantList &sessions, const ArchiveCommit &commit);
    void load();
};
