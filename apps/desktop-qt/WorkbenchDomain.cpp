#include <QRegularExpression>
#include <algorithm>
#include "WorkbenchDomain.h"
#include "ImageTranslation.h"
#include "LanguageSegments.h"
#include <QSet>
#include <QTextBoundaryFinder>
#include <QUrl>
#include <QUuid>
#include <QStringList>
#include <cmath>
#include <algorithm>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>

namespace {
using Map = QVariantMap;
using List = QVariantList;
const QStringList features{"chat", "translate", "dictionary"};
const QStringList locales{"vi", "en", "ja"};
const QStringList languages{"vi", "en", "ja", "zh", "zh-TW", "ko", "fr", "de", "es", "pt", "ru", "ar", "th", "id", "it", "nl", "pl", "tr", "hi"};
bool sourceLanguage(const QString &value) { return value == "auto" || languages.contains(value); }
const QStringList models{"demo.standard", "demo.slow", "demo.failure"};
const QStringList statuses{"running", "succeeded", "cancelled", "failed", "interrupted"};
const QStringList modes{"system", "light", "dark"};
const Map defaultAppearance{{"mode", "system"}, {"textSize", "medium"}, {"preset", "glass"}, {"accent", "auto"}};
const QStringList sizes{"small", "medium", "large"};
bool isString(const QVariant &v) { return v.metaType().id() == QMetaType::QString; }
bool isMap(const QVariant &v) { return v.metaType().id() == QMetaType::QVariantMap; }
bool isList(const QVariant &v) { return v.metaType().id() == QMetaType::QVariantList; }
bool finiteNumber(const QVariant &v) {
    const auto type = v.metaType().id();
    if (type != QMetaType::Int && type != QMetaType::LongLong && type != QMetaType::Double && type != QMetaType::UInt && type != QMetaType::ULongLong) return false;
    return std::isfinite(v.toDouble());
}
bool integer(const QVariant &v, double minimum = 0) {
    // Revisions/counts must be exact integers, not approximately integral floats.
    const auto n = v.toDouble();
    return finiteNumber(v) && n >= minimum && n <= 9007199254740991.0 && std::fpclassify(n - std::trunc(n)) == FP_ZERO;
}
Map freshSession(const QString &id, const QString &feature, const QVariant &model = QStringLiteral("ollama:llama3.2")) {
    return {{"id", id}, {"feature", feature}, {"title", ""}, {"draft", ""},
            {"model", model}, {"source", "en"}, {"target", "vi"},
            {"revision", 0}, {"output", ""}, {"messages", List{}}};
}
qsizetype find(const List &items, const QString &id) {
    for (qsizetype i = 0; i < items.size(); ++i)
        if (items[i].toMap().value("id").toString() == id) return i;
    return -1;
}
qsizetype running(const List &tasks, const QString &sessionID) {
    for (qsizetype i = 0; i < tasks.size(); ++i) {
        const auto task = tasks[i].toMap();
        if (task.value("status") == "running" && task.value("request").toMap().value("sessionID") == sessionID) return i;
    }
    return -1;
}
// A session with anything in it (Swift Session.hasWork).
bool hasWork(const Map &session) {
    return !session.value("messages").toList().isEmpty() || !session.value("output").toString().isEmpty() || !session.value("draft").toString().isEmpty() || !session.value("images").toList().isEmpty();
}
// The bridge's wall-clock stamp for this command (seconds since 1970), or 0 when absent.
double clock(const Map &p) { const auto value = p.value("_updated").toDouble(); return std::isfinite(value) && value > 0 ? value : 0; }
void cancelRunning(List &tasks, const QString &sessionID, double finished) {
    const auto i = running(tasks, sessionID);
    if (i < 0) return;
    auto task = tasks[i].toMap();
    task["status"] = "cancelled";
    if (finished > 0) task["finished"] = finished;
    tasks[i] = task;
}
// The JSON object inside a reply: strips a ```json fence or any text around the outermost braces.
QString dictionaryJSON(const QString &text) {
    const auto trimmed = text.trimmed();
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) return trimmed;
    const auto start = trimmed.indexOf('{'), end = trimmed.lastIndexOf('}');
    return start >= 0 && end > start ? trimmed.mid(start, end - start + 1) : trimmed;
}
bool validDictionary(const QString &text) {
    if (text.toUtf8().size() > 1048576) return false;
    const auto entry = QJsonDocument::fromJson(text.toUtf8()).object();
    for (const auto &key : {"headword", "pronunciation", "meaning"}) if (entry.value(key).toString().trimmed().isEmpty()) return false;
    const auto translations = entry.value("translations").toArray();
    if (translations.isEmpty() || translations.size() > 6) return false;
    const auto strings = [](const QJsonValue &value) {
        if (value.isUndefined() || value.isNull()) return true;
        if (!value.isArray()) return false;
        for (const auto &entry : value.toArray()) if (!entry.isString()) return false;
        return true;
    };
    for (const auto &key : {"partOfSpeech", "examples", "notes"}) if (!strings(entry.value(key))) return false;
    for (const auto &value : translations) {
        const auto translation = value.toObject();
        if (translation.value("text").toString().trimmed().isEmpty() || translation.value("pronunciation").toString().trimmed().isEmpty()) return false;
        for (const auto &key : {"partOfSpeech", "meaning", "usage", "nuance"}) {
            const auto field = translation.value(key);
            if (!field.isUndefined() && !field.isNull() && !field.isString()) return false;
        }
        for (const auto &key : {"examples", "collocations", "notes"}) if (!strings(translation.value(key))) return false;
    }
    return true;
}
// The title a session gets from its first question (Swift Session.firstTitle).
QString firstTitle(const Map &session) {
    if (session.value("feature") == "chat") for (const auto &value : session.value("messages").toList()) {
        const auto message = value.toMap(); if (message.value("role") == "user") return WorkbenchDomain::derivedTitle(message.value("text").toString(), message.value("images").toList());
    }
    return WorkbenchDomain::derivedTitle(session.value("draft").toString(), session.value("images").toList());
}
// A finished chat answer can be regenerated only while it is the newest message. Once the
// conversation moves on, the context frozen in its request is never read again: drop that
// copy so the workspace does not grow with the square of the conversation length.
void releaseSettledContext(List &tasks, const QString &sessionID, const QString &newestID) {
    for (auto &value : tasks) {
        auto task = value.toMap(); auto request = task.value("request").toMap();
        if (task.value("status") != "succeeded" || task.value("id") == newestID || request.value("feature") != "chat" || request.value("sessionID") != sessionID || request.value("messages").toList().isEmpty()) continue;
        request["messages"] = List{}; task["request"] = request; value = task;
    }
}
void setOutput(Map &session, const QString &taskID, const QString &output) {
    if (session.value("feature") != "chat") session["output"] = output;
    else {
        auto messages = session.value("messages").toList();
        const auto i = find(messages, taskID);
        if (i >= 0) { auto message = messages[i].toMap(); message["text"] = output; messages[i] = message; }
        session["messages"] = messages;
    }
}
}

namespace WorkbenchDomain {
qsizetype graphemeCount(const QString &text) {
    QTextBoundaryFinder boundaries(QTextBoundaryFinder::Grapheme, text);
    qsizetype count = 0;
    while (boundaries.toNextBoundary() > 0) ++count;
    return count;
}

static bool inputFits(const QString &feature, const QString &input, const QString &context, bool quickAI) {
    if (feature == "translate") return graphemeCount(input) <= translateLimit;
    if (feature == "dictionary")
        return graphemeCount(input) <= dictionaryTermLimit && graphemeCount(context) <= dictionaryContextLimit;
    return !quickAI || graphemeCount(input.trimmed()) <= quickQuestionLimit;
}

static QString graphemePrefix(const QString &text, int limit) {
    if (text.size() <= limit) return text;
    QTextBoundaryFinder boundaries(QTextBoundaryFinder::Grapheme, text);
    for (int i = 0; i < limit; ++i)
        if (boundaries.toNextBoundary() < 0) return text;
    return text.left(boundaries.position());
}

QString derivedTitle(const QString &draft, const QVariantList &images) {
    const auto text = draft.trimmed();
    const bool pathLike = text.startsWith("file://") || text.startsWith('/');
    if (!images.isEmpty() && (text.isEmpty() || pathLike)) return graphemePrefix(images.first().toMap().value("name").toString(), 64);
    if (pathLike) { const auto last = text.section('/', -1); if (!last.isEmpty()) return graphemePrefix(QUrl::fromPercentEncoding(last.toUtf8()), 64); }
    return graphemePrefix(text, 64).replace('\n', ' ');
}
// Accept the same older entries the result view can display. Optional annotations
// from a model may be malformed without invalidating the headword and its senses.
QVariant dictionaryEntry(const QString &text) {
    const auto object = QJsonDocument::fromJson(text.toUtf8()).object();
    if (!object.value("headword").isString() || !object.value("meaning").isString()
        || !object.value("translations").isArray()) return {};
    const auto strings = [](const QJsonValue &value) {
        QStringList list;
        for (const auto &item : value.toArray()) if (item.isString()) list.append(item.toString());
        return list;
    };
    auto entry = object.toVariantMap();
    for (const auto &key : {"examples", "notes"}) entry[key] = strings(object.value(key));

    List senses;
    for (const auto &value : object.value("translations").toArray()) {
        const auto sense = value.toObject();
        if (!sense.value("text").isString() || !sense.value("pronunciation").isString()) continue;
        auto row = sense.toVariantMap();
        for (const auto &key : {"examples", "collocations", "notes"}) row[key] = strings(sense.value(key));
        row.remove("exampleRegisters");
        const auto registers = sense.value("exampleRegisters");
        auto labels = strings(registers);
        if (registers.isArray() && labels.size() == registers.toArray().size()) {
            for (auto &label : labels) label = graphemePrefix(label.trimmed(), 40);
            row["exampleRegisters"] = labels;
        }
        senses.append(row);
        if (senses.size() == 6) break;
    }
    entry["translations"] = senses;
    const int index = object.value("contextSense").toInt(-1);
    if (index < 1 || index > senses.size()) entry.remove("contextSense");

    Map related;
    for (const auto &key : {"derived", "synonyms", "antonyms"}) {
        const auto group = object.value("related").toObject().value(key);
        const auto words = strings(group);
        if (words.size() != group.toArray().size()) continue;
        QStringList cleaned;
        for (const auto &raw : words) {
            const auto word = raw.trimmed();
            if (!word.isEmpty() && graphemeCount(word) <= dictionaryTermLimit) cleaned.append(word);
            if (cleaned.size() == 6) break;
        }
        if (!cleaned.isEmpty()) related[key] = cleaned;
    }
    if (related.isEmpty()) entry.remove("related");
    else entry["related"] = related;
    return entry;
}

QVariant dictionarySuggestions(const QString &text) {
    const auto json = dictionaryJSON(text); if (json.toUtf8().size() > 65536) return {};
    const auto object = QJsonDocument::fromJson(json.toUtf8()).object();
    if (!object.value("notFound").isBool() || !object.value("notFound").toBool()) return {};
    const auto clean = [](const QJsonValue &value, int limit) { const auto text = value.toString().trimmed(); return graphemeCount(text) <= limit ? text : QString(); };
    QVariantList suggestions;
    for (const auto &value : object.value("suggestions").toArray()) {
        if (suggestions.size() >= 5) break;
        const auto word = clean(value.isString() ? value : value.toObject().value("word"), 120); if (word.isEmpty()) continue;
        Map suggestion{{"word", word}};
        if (value.isObject()) for (const auto &[key, limit] : {std::pair{"partOfSpeech", 60}, std::pair{"meaning", 200}}) { const auto field = clean(value.toObject().value(key), limit); if (!field.isEmpty()) suggestion[key] = field; }
        suggestions.append(suggestion);
    }
    return suggestions;
}
int clearableHistory(const QVariantMap &state) {
    int count = 0;
    for (const auto &value : state.value("sessions").toList()) { const auto session = value.toMap(); if (session.value("comparisonParent").toString().isEmpty() && (hasWork(session) || session.value("archived").toBool())) ++count; }
    return count;
}
QVariantMap create(const QString &chatID, const QString &translateID) {
    return {{"schemaVersion", 1}, {"sessions", List{freshSession(chatID, "chat"), freshSession(translateID, "translate"), freshSession(chatID + "-dictionary", "dictionary")}},
            {"tasks", List{}}, {"active", Map{{"chat", chatID}, {"translate", translateID}, {"dictionary", chatID + "-dictionary"}}},
            {"feature", "chat"}, {"locale", "vi"}, {"appearance", defaultAppearance}};
}
static bool validImages(const QVariant &value) {
    if (!value.isValid() || value.isNull()) return true;
    if (value.metaType().id() != QMetaType::QVariantList || value.toList().size() > 4) return false;
    QSet<QString> ids;
    for (const auto &entry : value.toList()) {
        const auto image = entry.toMap(); const auto id = image.value("id").toString();
        if (QUuid(id).isNull() || id.contains('/') || id.contains('\\') || ids.contains(id) || image.value("name").metaType().id() != QMetaType::QString || !QStringList{"image/jpeg", "image/png", "image/webp", "image/gif"}.contains(image.value("mime").toString())) return false;
        ids.insert(id);
    }
    return true;
}
bool validModel(const QString &id) {
    if (models.contains(id)) return true;
    const auto prefix = id.section(':', 0, 0);
    if (!QStringList{"ollama", "lmstudio", "llamacpp", "openai", "claude", "gemini"}.contains(prefix) || id.size() <= prefix.size() + 1 || id.toUtf8().size() > 512) return false;
    for (const auto c : id) if (c.category() == QChar::Other_Control) return false;
    return true;
}
QString modelForNextRequest(const Map &state, const Map &session) {
    if (session.isEmpty()) return {};
    const auto model = session.value("model").toString();
    if (!session.value("comparisonParent").toString().isEmpty() ||
        (session.value("feature") == "chat" && !session.value("messages").toList().isEmpty())) return model;
    return state.value("defaultModel").isNull() ? model : state.value("defaultModel").toString();
}
bool validate(const Map &state) {
    const auto defaultModel = state.value("defaultModel");
    if (!defaultModel.isNull() && (!isString(defaultModel) || !validModel(defaultModel.toString()))) return false;
    for (const auto &key : {"rates", "runtime", "voice"}) if (state.contains(key) && !state.value(key).isNull() && !isMap(state.value(key))) return false;
    if (state.contains("disabledModules") && !state.value("disabledModules").isNull() && !isList(state.value("disabledModules")) && state.value("disabledModules").metaType().id() != QMetaType::QStringList) return false;
    for (const auto &module : state.value("disabledModules").toStringList()) if (!QStringList{"chat", "translate", "dictionary", "interpret", "thermal", "apps", "utilities"}.contains(module)) return false;
    const auto pins = state.value("pinnedModels");
    if (!pins.isNull()) {
        if (!isList(pins) && pins.metaType().id() != QMetaType::QStringList) return false;
        const auto entries = pins.toList();
        if (entries.size() > pinnedModelLimit) return false;
        QSet<QString> seen;
        for (const auto &entry : entries) {
            const auto model = entry.toString();
            if (!isString(entry) || !validModel(model) || seen.contains(model)) return false;
            seen.insert(model);
        }
    }
    const auto rates = state.value("rates").toMap(); if (rates.size() > 1000) return false;
    for (auto it = rates.begin(); it != rates.end(); ++it) {
        if (!isMap(it.value())) return false;
        const auto value = it.value().toMap();
        for (const auto &key : {"input", "output"}) if (!finiteNumber(value.value(key))) return false;
        static const QRegularExpression currencyCode("^[A-Z]{3}$");
        const auto a = value.value("input").toDouble(), b = value.value("output").toDouble();
        if (!validModel(it.key()) || a < 0 || b < 0 || a > 1000000 || b > 1000000 || !currencyCode.match(value.value("currency").toString()).hasMatch()) return false;
    }
    for (const auto &entry : state.value("tasks").toList()) {
        const auto rawUsage = entry.toMap().value("usage");
        if (rawUsage.isValid() && !rawUsage.isNull() && !isMap(rawUsage)) return false;
        const auto usage = rawUsage.toMap();
        for (auto it = usage.begin(); it != usage.end(); ++it) if ((it.key() != "input" && it.key() != "output") || !integer(it.value()) || it.value().toLongLong() < 0 || it.value().toLongLong() > 1000000000) return false;
    }
    if (state.contains("voice")) { const auto voice = state.value("voice").toMap(); if (!QStringList{"system", "edge", "openai", "gemini", "elevenlabs"}.contains(voice.value("provider").toString()) || voice.value("voice").toString().toUtf8().size() > 256) return false;
        const auto rate = voice.value("rate");
        if (!rate.isNull() && (!finiteNumber(rate) || rate.toDouble() < 0.5 || rate.toDouble() > 2)) return false;
    }
    if (state.contains("autoTranslate") && state.value("autoTranslate").metaType().id() != QMetaType::Bool) return false;
    if (state.contains("smartReset") && state.value("smartReset").metaType().id() != QMetaType::Bool) return false;
    if (state.contains("compareBySentence") && state.value("compareBySentence").metaType().id() != QMetaType::Bool) return false;
    if (state.contains("updates")) {
        // Update preferences (Swift UpdatePreferences): every field optional.
        if (!isMap(state.value("updates"))) return false; const auto updates = state.value("updates").toMap();
        if (updates.contains("autoCheck") && updates.value("autoCheck").metaType().id() != QMetaType::Bool) return false;
        if (updates.contains("snoozedVersion") && (!isString(updates.value("snoozedVersion")) || updates.value("snoozedVersion").toString().size() > 64)) return false;
        const auto until = updates.value("snoozedUntil");
        if (!until.isNull() && !finiteNumber(until)) return false;
    }
    if (!state.value("featureLeft").isNull()) {
        if (!isMap(state.value("featureLeft"))) return false;
        const auto left = state.value("featureLeft").toMap();
        for (auto it = left.begin(); it != left.end(); ++it)
            if (!features.contains(it.key()) || !finiteNumber(it.value())) return false;
    }
    if (state.contains("quickTranslate")) {
        const auto quick = state.value("quickTranslate").toMap(); const auto primary = quick.value("primary").toString(), secondary = quick.value("secondary").toString();
        if (!languages.contains(primary) || (!secondary.isEmpty() && (!languages.contains(secondary) || secondary == primary))) return false;
    }
    if (state.contains("autoTranslateDelay") && (!integer(state.value("autoTranslateDelay"),100) || state.value("autoTranslateDelay").toInt()>5000)) return false;
    if (state.contains("runtime")) { const auto runtime = state.value("runtime").toMap(); if (!QList<int>{1,2,4}.contains(runtime.value("parallel").toInt()) || !QList<int>{2048,4096,8192,16384,32768}.contains(runtime.value("context").toInt())) return false; }
    if (state.contains("prompts")) {
        if (!isList(state.value("prompts")) || state.value("prompts").toList().size() > 500) return false;
        QSet<QString> ids;
        for (const auto &value : state.value("prompts").toList()) { const auto prompt = value.toMap(); const auto id = prompt.value("id").toString(); if (id.isEmpty() || ids.contains(id) || prompt.value("name").toString().isEmpty() || prompt.value("name").toString().size() > 100 || prompt.value("text").toString().toUtf8().size() > 32768) return false; ids.insert(id); }
    }
    if (!integer(state.value("schemaVersion")) || state.value("schemaVersion").toInt() != 1 ||
        !locales.contains(state.value("locale").toString()) || !features.contains(state.value("feature").toString()) ||
        !isList(state.value("sessions")) || !isList(state.value("tasks")) || !isMap(state.value("active"))) return false;
    if (state.contains("appearance") && !state.value("appearance").isNull()) {
        const auto appearance = state.value("appearance").toMap();
        if (appearance.value("preset").toString() != "glass") return false;
        if (!QStringList{"auto", "violet", "pink", "teal", "green", "amber", "red"}.contains(appearance.value("accent", "auto").toString())) return false;
        if (!modes.contains(appearance.value("mode").toString()) || !sizes.contains(appearance.value("textSize").toString())) return false;
    }
    if (state.contains("shell") && !state.value("shell").isNull() &&
        state.value("shell").toMap().value("navigationCollapsed").metaType().id() != QMetaType::Bool) return false;
    const auto sessions = state.value("sessions").toList(), tasks = state.value("tasks").toList();
    QSet<QString> sessionIDs, taskIDs;
    for (const auto &value : sessions) {
        if (!isMap(value)) return false;
        const auto s = value.toMap();
        for (const auto &key : {"id", "title", "draft", "output"}) if (!isString(s.value(key))) return false;
        const auto id = s.value("id").toString();
        if (id.isEmpty() || sessionIDs.contains(id) || !features.contains(s.value("feature").toString()) ||
            !validModel(s.value("model").toString()) || !sourceLanguage(s.value("source").toString()) ||
            !languages.contains(s.value("target").toString()) || !integer(s.value("revision")) || !isList(s.value("messages"))) return false;
        if (!validImages(s.value("images")) || (s.contains("archived") && s.value("archived").metaType().id() != QMetaType::Bool) || (s.contains("systemPrompt") && (!isString(s.value("systemPrompt")) || s.value("systemPrompt").toString().toUtf8().size() > 32768))) return false;
        if (s.contains("translationStyle") && !QStringList{"general", "formal", "casual", "business", "technical", "natural"}.contains(s.value("translationStyle").toString())) return false;
        if (s.contains("translationMode") && !QStringList{"translate", "annotate", "phonetic", "rewrite"}.contains(s.value("translationMode").toString())) return false;
        if (s.contains("carefulReasoning") && s.value("carefulReasoning").metaType().id() != QMetaType::Bool) return false;
        if (s.contains("archivedAt")) { bool ok = false; const auto at = s.value("archivedAt").toDouble(&ok); if (!ok || !std::isfinite(at) || at < 0) return false; }
        if (s.contains("reasoningEffort") && !QStringList{"auto", "low", "medium", "high"}.contains(s.value("reasoningEffort").toString())) return false;
        sessionIDs.insert(id);
        QSet<QString> messageIDs;
        for (const auto &entry : s.value("messages").toList()) {
            const auto message = entry.toMap();
            const auto messageID = message.value("id").toString();
            if (!isMap(entry) || !isString(message.value("id")) || messageID.isEmpty() || messageIDs.contains(messageID) ||
                !QStringList{"user", "assistant", "system"}.contains(message.value("role").toString()) || !isString(message.value("text")) || !validImages(message.value("images"))) return false;
            messageIDs.insert(messageID);
        }
    }
    for (const auto &feature : features) {
        const auto i = find(sessions, state.value("active").toMap().value(feature).toString());
        if (i < 0 || sessions[i].toMap().value("feature") != feature || sessions[i].toMap().value("archived").toBool()) return false;
    }
    for (const auto &value : tasks) {
        const auto task = value.toMap(), request = task.value("request").toMap();
        const auto id = task.value("id").toString();
        const auto i = find(sessions, request.value("sessionID").toString());
        if (!isMap(value) || id.isEmpty() || taskIDs.contains(id) || !isString(task.value("id")) ||
            !isString(task.value("attemptID")) || task.value("attemptID").toString().isEmpty() ||
            (task.contains("attemptNumber") && !integer(task.value("attemptNumber"), 1)) ||
            !statuses.contains(task.value("status").toString()) || !isString(task.value("output")) ||
            !isMap(task.value("request")) || i < 0 || sessions[i].toMap().value("feature") != request.value("feature") ||
            !validModel(request.value("model").toString()) || !isString(request.value("input")) ||
            !integer(request.value("revision")) || !locales.contains(request.value("locale").toString()) ||
            !sourceLanguage(request.value("source").toString()) || !languages.contains(request.value("target").toString())) return false;
        if (request.contains("carefulReasoning") && request.value("carefulReasoning").metaType().id() != QMetaType::Bool) return false;
        if (request.contains("reasoningEffort") && !QStringList{"auto", "low", "medium", "high"}.contains(request.value("reasoningEffort").toString())) return false;
        for (const auto *key : {"started", "finished"}) {
            const auto time = task.value(key);
            if (!time.isNull() && !finiteNumber(time)) return false;
        }
        if (!request.value("messages").isNull() && !isList(request.value("messages"))) return false;
        for (const auto &value : request.value("messages").toList()) {
            const auto message = value.toMap(); if (!QStringList{"user", "assistant", "system"}.contains(message.value("role").toString()) || !isString(message.value("content")) || !validImages(message.value("images"))) return false;
        }
        taskIDs.insert(id);
    }
    QSet<QString> busy;
    for (const auto &value : tasks) {
        const auto task = value.toMap();
        if (task.value("status") != "running") continue;
        const auto sessionID = task.value("request").toMap().value("sessionID").toString();
        if (busy.contains(sessionID)) return false;
        busy.insert(sessionID);
    }
    return true;
}
// Reverse the retired renderer's UTF-8-as-MacRoman title only if the entire
// sequence is reversible and the result has fewer signs of that encoding error.
static QString repairedTitle(const QString &title) {
    static const QStringList markers{QStringLiteral("√"), QStringLiteral("·∫"), QStringLiteral("‚Ä"),
                                     QStringLiteral("¬"), QStringLiteral("·ªõ"), QStringLiteral("·ªô"),
                                     QStringLiteral("·ªá"), QStringLiteral("Ã")};
    if (std::none_of(markers.cbegin(), markers.cend(), [&](const QString &marker) { return title.contains(marker); }))
        return title;
    // Bytes 0x80..0xff. This legacy codec is optional in Qt builds without ICU.
    static const QString highBytes = QStringLiteral(
        "ÄÅÇÉÑÖÜáàâäãåçéè"
        "êëíìîïñóòôöõúùûü"
        "†°¢£§•¶ß®©™´¨≠ÆØ"
        "∞±≤≥¥µ∂∑∏π∫ªºΩæø"
        "¿¡¬√ƒ≈∆«»… ÀÃÕŒœ"
        "–—“”‘’÷◊ÿŸ⁄€‹›ﬁﬂ"
        "‡·‚„‰ÂÊÁËÈÍÎÏÌÓÔ"
        "ÒÚÛÙıˆ˜¯˘˙˚¸˝˛ˇ");
    QByteArray bytes;
    bytes.reserve(title.size());
    for (const QChar c : title) {
        if (c.unicode() < 128) bytes.append(char(c.unicode()));
        else {
            const auto index = highBytes.indexOf(c);
            if (index < 0) return title;
            bytes.append(char(128 + index));
        }
    }
    if (!bytes.isValidUtf8()) return title;
    const auto decoded = QString::fromUtf8(bytes);
    const auto oddities = [](const QString &value) {
        static const QString signs = QStringLiteral("√·∫‚Ä¬Ã©®¢£¶°±≠∞∂∑∏π∆ƒΩœø¿ªº¡");
        return std::count_if(value.cbegin(), value.cend(), [](QChar c) { return signs.contains(c); });
    };
    return oddities(decoded) < oddities(title) ? decoded : title;
}

QVariantMap recover(const Map &saved, bool repairStoredTitles) {
    // Check the required collections before migration can turn a wrong type into an empty list.
    if (!isList(saved.value("sessions")) || !isList(saved.value("tasks")) || !isMap(saved.value("active"))) return {};
    auto state = saved;
    state.remove("bridge");
    const auto storedModules = state.value("disabledModules");
    if (isList(storedModules) || storedModules.metaType().id() == QMetaType::QStringList) {
        auto disabled = storedModules.toStringList();
        if (disabled.removeAll("bridge")) state["disabledModules"] = disabled;
    }
    auto legacySessions = state.value("sessions").toList();
    auto legacyActive = state.value("active").toMap();
    bool hasDictionary = false;
    for (const auto &value : legacySessions) if (value.toMap().value("feature") == "dictionary") hasDictionary = true;
    if (!hasDictionary && !legacyActive.contains("dictionary")) {
        QString dictionaryID = "native-dictionary";
        while (find(legacySessions, dictionaryID) >= 0) dictionaryID += "-new";
        legacySessions.append(freshSession(dictionaryID, "dictionary"));
        legacyActive["dictionary"] = dictionaryID;
        state["sessions"] = legacySessions; state["active"] = legacyActive;
    }
    if (state.value("defaultModel").isNull()) state.remove("defaultModel");
    auto migratedSessions = state.value("sessions").toList(), migratedTasks = state.value("tasks").toList();
    for (auto &value : migratedSessions) {
        auto session = value.toMap();
        if (session.value("model").toString().startsWith("demo.")) session["model"] = "ollama:llama3.2";
        if (repairStoredTitles && isString(session.value("title"))) session["title"] = repairedTitle(session.value("title").toString());
        value = session;
    }
    for (auto &value : migratedTasks) { auto task = value.toMap(); auto request = task.value("request").toMap(); if (request.value("model").toString().startsWith("demo.")) request["model"] = "ollama:llama3.2"; task["request"] = request; value = task; }
    state["sessions"] = migratedSessions; state["tasks"] = migratedTasks;
    const auto storedAppearance = state.value("appearance");
    auto appearance = storedAppearance.isNull() ? defaultAppearance : storedAppearance.toMap();
    const auto preset = appearance.value("preset");
    if (!preset.isNull() && !QStringList{"graphite", "glass", "paper", "corporate", "midnight"}.contains(preset.toString())) return {};
    if (preset == "midnight") {
        if (!modes.contains(appearance.value("mode").toString())) return {};
        appearance["mode"] = "dark";
    }
    appearance["preset"] = "glass";
    state["appearance"] = appearance;
    if (!validate(state)) return {};
    auto tasks = state.value("tasks").toList();
    for (auto &value : tasks) {
        auto task = value.toMap();
        if (task.value("status") == "running") { task["status"] = "interrupted"; value = task; }
    }
    for (const auto &value : state.value("sessions").toList()) {
        const auto session = value.toMap(); const auto messages = session.value("messages").toList();
        if (session.value("feature") == "chat") releaseSettledContext(tasks, session.value("id").toString(), messages.value(messages.size() - 1).toMap().value("id").toString());
    }
    state["tasks"] = tasks;
    return state;
}
namespace {
// Returning after the feature's break with completed, saved work opens a new turn and remembers the
// old one (Swift applySmartReset). Drafts, running work and unfinished turns are never replaced.
// The transient notice travels as "_resetNotice" for the bridge to lift out before saving.
void applySmartReset(Map &state, const QString &feature, double now, const QString &freshID) {
    if (state.contains("smartReset") && !state.value("smartReset").toBool()) return;
    const QMap<QString, double> resetAfter{{"translate", 7200}, {"dictionary", 1800}};
    auto left = state.value("featureLeft").toMap();
    if (!resetAfter.contains(feature) || !left.contains(feature) || now <= 0) return;
    const auto leftAt = left.value(feature).toDouble(); left.remove(feature); state["featureLeft"] = left;
    auto sessions = state.value("sessions").toList(); auto active = state.value("active").toMap(); const auto tasks = state.value("tasks").toList();
    const auto activeID = active.value(feature).toString(); const auto index = find(sessions, activeID);
    if (now - leftAt < resetAfter.value(feature) || index < 0 || sessions[index].toMap().value("output").toString().isEmpty() || running(tasks, activeID) >= 0) return;
    for (const auto &value : tasks) { const auto task = value.toMap(); if (task.value("request").toMap().value("sessionID") == activeID) { if (task.value("status") == "interrupted") return; break; } }
    const auto previous = sessions[index].toMap(); auto fresh = freshSession(freshID, feature);
    for (const auto &key : {"source", "target"}) fresh[key] = previous.value(key, fresh.value(key));
    fresh["model"] = state.value("defaultModel", previous.value("model"));
    sessions.prepend(fresh); active[feature] = freshID; state["sessions"] = sessions; state["active"] = active;
    state["_resetNotice"] = Map{{"feature", feature}, {"previousID", activeID}};
}
}
QVariantMap command(const Map &original, const QString &name, const Map &p, const QString &id, const QString &attemptID, bool *clearedOutput) {
    if (clearedOutput) *clearedOutput = false;
    auto state = original;
    // Smart reset: a setting, the moment a feature is left, the launch check and reopening the previous turn.
    if (name == "defaultModel") {
        if (!validModel(p.value("value").toString())) return original;
        state["defaultModel"] = p.value("value"); return state;
    }
    if (name == "smartReset") {
        if (p.value("value").metaType().id() != QMetaType::Bool) return original;
        state["smartReset"] = p.value("value"); return state;
    }
    if (name == "leave") {
        if (clock(p) <= 0) return original;
        auto left = state.value("featureLeft").toMap(); left[state.value("feature").toString()] = clock(p); state["featureLeft"] = left; return state;
    }
    if (name == "launch") { applySmartReset(state, state.value("feature").toString(), clock(p), id); return state; }
    // Background update checks (nil = on) and "Remind me in 24 hours" for one version (Swift UpdatePreferences).
    if (name == "autoCheckUpdates") {
        if (p.value("value").metaType().id() != QMetaType::Bool) return original;
        auto updates = state.value("updates").toMap(); updates["autoCheck"] = p.value("value"); state["updates"] = updates; return state;
    }
    if (name == "snoozeUpdate") {
        const auto version = p.value("version").toString().trimmed();
        if (version.isEmpty() || version.size() > 64 || clock(p) <= 0) return original;
        auto updates = state.value("updates").toMap(); updates["snoozedVersion"] = version; updates["snoozedUntil"] = clock(p) + 86400; state["updates"] = updates; return state;
    }
    // Delete a session that is not running, comparisons with it (Swift removeSession). The bridge keeps
    // the removed session for Undo ("restoreSession"); an active one is replaced by the next or a fresh one.
    if (name == "removeSession") {
        auto sessions = state.value("sessions").toList(), tasks = state.value("tasks").toList(); auto active = state.value("active").toMap();
        const auto target = p.value("sessionID").toString(); const auto index = find(sessions, target); if (index < 0) return original;
        const auto item = sessions[index].toMap(); const auto feature = item.value("feature").toString();
        QSet<QString> ids{target}; for (const auto &value : sessions) if (value.toMap().value("comparisonParent") == target) ids.insert(value.toMap().value("id").toString());
        for (const auto &removedID : ids) if (running(tasks, removedID) >= 0) return original;
        for (qsizetype i = sessions.size(); i-- > 0;) if (ids.contains(sessions[i].toMap().value("id").toString())) sessions.removeAt(i);
        for (qsizetype i = tasks.size(); i-- > 0;) if (ids.contains(tasks[i].toMap().value("request").toMap().value("sessionID").toString())) tasks.removeAt(i);
        if (active.value(feature) == target) {
            QString next; for (const auto &value : sessions) { const auto other = value.toMap(); if (other.value("feature") == feature && !other.value("archived").toBool() && other.value("comparisonParent").toString().isEmpty()) { next = other.value("id").toString(); break; } }
            if (next.isEmpty()) { auto fresh = freshSession(id, feature, state.value("defaultModel", item.value("model"))); for (const auto &key : {"source", "target"}) fresh[key] = item.value(key); sessions.prepend(fresh); next = id; }
            active[feature] = next;
        }
        state["sessions"] = sessions; state["tasks"] = tasks; state["active"] = active; return validate(state) ? state : original;
    }
    if (name == "restoreSession") {
        auto sessions = state.value("sessions").toList(), tasks = state.value("tasks").toList(); auto active = state.value("active").toMap();
        const auto item = p.value("session").toMap(); const auto restoredID = item.value("id").toString();
        if (restoredID.isEmpty() || find(sessions, restoredID) >= 0) return original;
        sessions.insert(qBound(qsizetype(0), qsizetype(p.value("index").toLongLong()), sessions.size()), item);
        const auto appendMissing = [](List &items, const List &removed) {
            if (removed.isEmpty()) return;
            QSet<QString> known;
            for (const auto &value : items) known.insert(value.toMap().value("id").toString());
            for (const auto &value : removed) {
                const auto id = value.toMap().value("id").toString();
                if (known.contains(id)) continue;
                items.append(value);
                known.insert(id);
            }
        };
        appendMissing(sessions, p.value("comparisons").toList());
        appendMissing(tasks, p.value("tasks").toList());
        if (!item.value("archived").toBool()) active[item.value("feature").toString()] = restoredID;
        state["sessions"] = sessions; state["tasks"] = tasks; state["active"] = active; return validate(state) ? state : original;
    }
    // Model comparison layout (Swift compareBySentence): sentence rows instead of whole columns.
    if (name == "compareBySentence") {
        if (p.value("value").metaType().id() != QMetaType::Bool) return original;
        state["compareBySentence"] = p.value("value"); return state;
    }
    // "Clear history" (Swift clearHistory): every Chat, Translate and Dictionary session goes, archived
    // and favourites included; each feature keeps one empty session with its model and pair. Refused
    // while anything runs. The bridge clears Interpretation and persists only validated state.
    if (name == "clearHistory") {
        for (const auto &value : state.value("tasks").toList()) if (value.toMap().value("status") == "running") return original;
        const auto oldSessions = state.value("sessions").toList(); auto active = state.value("active").toMap(); List fresh;
        for (const auto &feature : features) {
            auto next = freshSession(id + "-" + feature, feature); const auto previous = find(oldSessions, active.value(feature).toString());
            if (previous >= 0) for (const auto &key : {"model", "source", "target"}) next[key] = oldSessions[previous].toMap().value(key);
            next["model"] = state.value("defaultModel", next.value("model"));
            fresh.append(next); active[feature] = next.value("id");
        }
        state["sessions"] = fresh; state["tasks"] = List{}; state["active"] = active; return state;
    }
    if (name == "reopenPrevious") {
        auto sessions = state.value("sessions").toList(); auto active = state.value("active").toMap();
        const auto feature = p.value("feature").toString(), previousID = p.value("previousID").toString(); const auto previous = find(sessions, previousID);
        if (previous < 0 || sessions[previous].toMap().value("feature") != feature || sessions[previous].toMap().value("archived").toBool()) return original;
        // The empty replacement turn leaves with the notice; the previous work becomes active again.
        const auto freshIndex = find(sessions, active.value(feature).toString());
        if (freshIndex >= 0 && freshIndex != previous && !hasWork(sessions[freshIndex].toMap())) sessions.removeAt(freshIndex);
        active[feature] = previousID; state["sessions"] = sessions; state["active"] = active; state["feature"] = feature; return state;
    }
    // Bulk history operations preserve active work, drafts, favorites and comparison parents.
    // They construct a candidate snapshot first; callers persist only validated state.
    if (name == "trimHistory") {
        const auto keep = p.value("keep").toInt(); if (!QList<int>{20, 100, 500, 1000}.contains(keep)) return original;
        auto tasks = state.value("tasks").toList(); for (const auto &value : tasks) if (value.toMap().value("status") == "running") return original;
        auto sessions = state.value("sessions").toList(); const auto active = state.value("active").toMap().values(); QMap<QString, int> counts; QSet<QString> removed;
        QSet<QString> protectedParents;
        for (const auto &value : sessions) { const auto child = value.toMap(); if (active.contains(child.value("id")) || child.value("favorite").toBool()) protectedParents.insert(child.value("comparisonParent").toString()); }
        auto ordered = sessions;
        std::stable_sort(ordered.begin(), ordered.end(), [](const QVariant &a, const QVariant &b) { return a.toMap().value("updated").toDouble() > b.toMap().value("updated").toDouble(); });
        for (const auto &value : ordered) { const auto item = value.toMap(); if (protectedParents.contains(item.value("id").toString()) || !item.value("comparisonParent").toString().isEmpty() || active.contains(item.value("id")) || item.value("favorite").toBool() || (!item.value("draft").toString().isEmpty() && (item.value("feature") == "chat" || item.value("output").toString().isEmpty()))) continue;
            if (++counts[item.value("feature").toString()] > keep) removed.insert(item.value("id").toString());
        }
        for (const auto &value : sessions) if (removed.contains(value.toMap().value("comparisonParent").toString())) removed.insert(value.toMap().value("id").toString());
        for (qsizetype i = sessions.size(); i-- > 0;) if (removed.contains(sessions[i].toMap().value("id").toString())) sessions.removeAt(i);
        for (qsizetype i = tasks.size(); i-- > 0;) if (removed.contains(tasks[i].toMap().value("request").toMap().value("sessionID").toString())) tasks.removeAt(i);
        state["sessions"] = sessions; state["tasks"] = tasks; return state;
    }
    // Disabling a module cancels only its owned tasks, leaving other features untouched.
    if (name == "module") {
        const auto module = p.value("id").toString();
        if (!QStringList{"chat", "translate", "dictionary", "interpret", "thermal", "apps", "utilities"}.contains(module) || p.value("enabled").metaType().id() != QMetaType::Bool) return original;
        auto disabled = state.value("disabledModules").toStringList();
        // The last enabled workspace page cannot be switched off (Swift lockedModule).
        if (!p.value("enabled").toBool() && module != "utilities") {
            int enabled = 0; for (const auto &page : {"chat", "translate", "interpret", "dictionary", "thermal", "apps"}) if (!disabled.contains(page)) ++enabled;
            if (enabled == 1 && !disabled.contains(module)) return original;
        }
        disabled.removeAll(module); if (!p.value("enabled").toBool()) disabled.append(module); state["disabledModules"] = disabled;
        auto jobs = state.value("tasks").toList(); for (auto &value : jobs) { auto job = value.toMap(); if (disabled.contains(job.value("request").toMap().value("feature").toString()) && job.value("status") == "running") { job["status"] = "cancelled"; value = job; } }; state["tasks"] = jobs; return state;
    }
    const auto disabled = state.value("disabledModules").toStringList();
    if ((name == "navigate" && disabled.contains(p.value("feature").toString())) || (name == "route" && disabled.contains(p.value("value").toString() == "everywhere" ? "translate" : p.value("value").toString()))) return original;
    if (name == "retry") {
        for (const auto &value : state.value("tasks").toList()) { const auto task = value.toMap(); if (task.value("id") == p.value("taskID") && disabled.contains(task.value("request").toMap().value("feature").toString())) return original; }
    }
    if (name == "submit" || name == "retry") {
        for (const auto &session : state.value("sessions").toList()) if (session.toMap().value("id") == p.value("sessionID") && disabled.contains(session.toMap().value("feature").toString())) return original;
    }
    if (name == "savePrompt" || name == "deletePrompt") {
        auto prompts = state.value("prompts").toList();
        if (name == "deletePrompt") { for (qsizetype i = prompts.size(); i-- > 0;) if (prompts[i].toMap().value("id") == p.value("id")) prompts.removeAt(i); }
        else {
            const auto title = p.value("name").toString().trimmed(), text = p.value("text").toString();
            if (title.isEmpty() || title.size() > 100 || text.toUtf8().size() > 32768 || prompts.size() >= 500) return original;
            bool found = false; for (auto &value : prompts) { auto prompt = value.toMap(); if (prompt.value("name") == title) { prompt["text"] = text; value = prompt; found = true; } }
            if (!found) prompts.append(Map{{"id", id}, {"name", title}, {"text", text}});
        }
        state["prompts"] = prompts; return state;
    }
    if (name == "togglePinnedModel") {
        const auto model = p.value("value").toString();
        if (!validModel(model)) return original;
        auto pins = state.value("pinnedModels").toStringList();
        if (!pins.removeOne(model)) {
            if (pins.size() >= pinnedModelLimit) return original;
            pins.append(model);
        }
        if (pins.isEmpty()) state.remove("pinnedModels");
        else state["pinnedModels"] = pins;
        return state;
    }
    if (name == "usageRate") {
        const auto model = p.value("model").toString(), currency = p.value("currency").toString();
        bool aOK = false, bOK = false; const auto a = p.value("input").toDouble(&aOK), b = p.value("output").toDouble(&bOK);
        if (!aOK || !bOK || !std::isfinite(a) || !std::isfinite(b) || a < 0 || b < 0 || a > 1000000 || b > 1000000 || !QRegularExpression("^[A-Z]{3}$").match(currency).hasMatch() || model.size() > 512 || !model.contains(':')) return original;
        auto rates = state.value("rates").toMap(); if (rates.size() >= 1000 && !rates.contains(model)) return original;
        rates[model] = Map{{"input", a}, {"output", b}, {"currency", currency}}; state["rates"] = rates; return state;
    }
    if (name == "voice") {
        if (!QStringList{"system", "edge", "openai", "gemini", "elevenlabs"}.contains(p.value("provider").toString()) || p.value("voice").toString().toUtf8().size() > 256) return original;
        Map voice{{"provider", p.value("provider")}, {"voice", p.value("voice")}};
        // Speaking rate multiplier (Swift VoicePreferences.rate): 0.5–2, kept only for providers that honour it.
        if (p.contains("rate") && !p.value("rate").isNull()) { bool ok = false; const auto rate = p.value("rate").toDouble(&ok); if (!ok || !std::isfinite(rate) || rate < 0.5 || rate > 2) return original; voice["rate"] = rate; }
        else if (state.value("voice").toMap().contains("rate")) voice["rate"] = state.value("voice").toMap().value("rate");
        state["voice"] = voice; return state;
    }
    if (name == "autoTranslate") {
        if (p.value("enabled").metaType().id() != QMetaType::Bool || !integer(p.value("delay"),100) || p.value("delay").toInt()>5000) return original;
        state["autoTranslate"] = p.value("enabled"); state["autoTranslateDelay"] = p.value("delay"); return state;
    }
    if (name == "runtime") {
        if (!QList<int>{1,2,4}.contains(p.value("parallel").toInt()) || !QList<int>{2048,4096,8192,16384,32768}.contains(p.value("context").toInt())) return original;
        state["runtime"] = Map{{"parallel", p.value("parallel").toInt()}, {"context", p.value("context").toInt()}}; return state;
    }
    if (name == "deleteArchived") {
        auto records = state.value("sessions").toList(), jobs = state.value("tasks").toList();
        const auto archivedID = p.value("sessionID").toString(); const auto index = find(records, archivedID);
        if (index < 0 || !records[index].toMap().value("archived").toBool()) return original;
        QSet<QString> ids{archivedID}; for (const auto &record : records) if (record.toMap().value("comparisonParent") == archivedID) ids.insert(record.toMap().value("id").toString());
        for (const auto &job : jobs) if (ids.contains(job.toMap().value("request").toMap().value("sessionID").toString()) && job.toMap().value("status") == "running") return original;
        for (qsizetype i = records.size(); i-- > 0;) if (ids.contains(records[i].toMap().value("id").toString())) records.removeAt(i);
        for (qsizetype i = jobs.size(); i-- > 0;) if (ids.contains(jobs[i].toMap().value("request").toMap().value("sessionID").toString())) jobs.removeAt(i);
        state["sessions"] = records; state["tasks"] = jobs; return validate(state) ? state : original;
    }
    // Comparison children retain the parent revision so stale results cannot be adopted.
    if (name == "compare") {
        auto sessions = state.value("sessions").toList(), tasks = state.value("tasks").toList();
        const auto parentID = p.value("sessionID").toString(); const auto position = find(sessions, parentID); if (position < 0) return original;
        auto parent = sessions[position].toMap(); auto selected = p.value("models").toStringList(); selected.removeDuplicates();
        if (parent.value("feature") != "translate" || parent.value("draft").toString().trimmed().isEmpty() || graphemeCount(parent.value("draft").toString()) > translateLimit || selected.size() < 2 || selected.size() > 3) return original;
        for (const auto &model : selected) if (!validModel(model)) return original;
        QSet<QString> obsolete; for (qsizetype i = sessions.size(); i-- > 0;) if (sessions[i].toMap().value("comparisonParent") == parentID) { obsolete.insert(sessions[i].toMap().value("id").toString()); sessions.removeAt(i); }
        for (qsizetype i = tasks.size(); i-- > 0;) if (obsolete.contains(tasks[i].toMap().value("request").toMap().value("sessionID").toString())) tasks.removeAt(i);
        parent.remove("assemblyParts"); if (clock(p) > 0) parent["updated"] = clock(p); sessions[find(sessions, parentID)] = parent; state["sessions"] = sessions; state["tasks"] = tasks;
        for (const auto &model : selected) {
            const auto childID = QUuid::createUuid().toString(QUuid::WithoutBraces); auto child = freshSession(childID, "translate");
            for (const auto &key : {"draft", "source", "target", "translationStyle", "translationMode", "reasoningEffort"}) if (parent.contains(key)) child[key] = parent.value(key);
            child["model"] = model; child["comparisonParent"] = parentID; child["comparisonRevision"] = parent.value("revision");
            auto values = state.value("sessions").toList(); values.append(child); state["sessions"] = values;
            state = command(state, "submit", {{"sessionID", childID}, {"_updated", clock(p)}}, QUuid::createUuid().toString(QUuid::WithoutBraces), QUuid::createUuid().toString(QUuid::WithoutBraces));
        }
        return state;
    }
    auto sessions = state.value("sessions").toList(), tasks = state.value("tasks").toList();
    auto active = state.value("active").toMap();
    const auto sessionID = p.value("sessionID", active.value(state.value("feature").toString())).toString();
    const auto index = find(sessions, sessionID);
    auto item = index >= 0 ? sessions[index].toMap() : Map{};
    if (QStringList{"draft", "pair", "translationOptions", "reasoning", "addImage", "removeImage", "archive"}.contains(name)) {
        for (const auto &value : sessions) if (value.toMap().value("comparisonParent") == sessionID) cancelRunning(tasks, value.toMap().value("id").toString(), clock(p));
        item.remove("assemblyParts");
    }
    if (name == "adoptComparison" || name == "useSentence" || name == "adoptAssembly") {
        if (index < 0 || running(tasks, sessionID) >= 0) return original;
        if (name == "adoptAssembly") {
            const auto parts = item.value("assemblyParts").toMap(); const auto count = LanguageSegments::sentences(item.value("draft").toString()).size(); QStringList output;
            for (int i = 0; i < count; ++i) { if (!parts.contains(QString::number(i))) return original; output.append(parts.value(QString::number(i)).toString()); }
            if (count > 0) item["output"] = output.join('\n');
        } else {
            const auto ci = find(sessions, p.value("childID").toString()); if (ci < 0) return original; const auto child = sessions[ci].toMap();
            bool succeeded = false; for (const auto &value : tasks) if (value.toMap().value("request").toMap().value("sessionID") == child.value("id") && value.toMap().value("status") == "succeeded") succeeded = true;
            if (!succeeded || child.value("comparisonParent") != sessionID || child.value("comparisonRevision") != item.value("revision") || running(tasks, child.value("id").toString()) >= 0) return original;
            if (name == "adoptComparison") { item["output"] = child.value("output"); item["model"] = child.value("model"); }
            else { const auto translated = LanguageSegments::sentences(child.value("output").toString()); const auto source = LanguageSegments::sentences(item.value("draft").toString()); const auto row = p.value("index").toInt(); if (translated.size() != source.size() || row < 0 || row >= translated.size()) return original; auto parts = item.value("assemblyParts").toMap(); parts[QString::number(row)] = translated[row]; item["assemblyParts"] = parts; }
        }
        if (clock(p) > 0) item["updated"] = clock(p);
        sessions[index] = item; state["sessions"] = sessions; return state;
    }
    // Navigation changes selection without mutating drafts or task identities.
    if (name == "navigate" && features.contains(p.value("feature").toString())) {
        const auto next = p.value("feature").toString(), previousFeature = state.value("feature").toString();
        if (next != previousFeature && clock(p) > 0) { auto left = state.value("featureLeft").toMap(); left[previousFeature] = clock(p); state["featureLeft"] = left; }
        state["feature"] = next;
        state["sessions"] = sessions; state["active"] = active; applySmartReset(state, next, clock(p), id);
        sessions = state.value("sessions").toList(); active = state.value("active").toMap();
    }
    else if (name == "select" && index >= 0 && !item.value("archived").toBool()) { state["feature"] = item.value("feature"); active[item.value("feature").toString()] = item.value("id"); }
    // Quick translate's pair; choosing the current secondary as primary swaps the two.
    else if ((name == "quickTranslatePrimary" || name == "quickTranslateSecondary") && (languages.contains(p.value("value").toString()) || (name == "quickTranslateSecondary" && p.value("value").toString().isEmpty()))) {
        auto quick = state.value("quickTranslate").toMap(); const auto value = p.value("value").toString();
        if (!quick.contains("primary")) { quick["primary"] = "vi"; for (const auto &entry : sessions) if (entry.toMap().value("id") == active.value("translate")) quick["primary"] = entry.toMap().value("target"); }
        if (name == "quickTranslatePrimary") { if (quick.value("secondary") == value) quick["secondary"] = quick.value("primary"); quick["primary"] = value; }
        else if (value != quick.value("primary").toString()) quick["secondary"] = value;
        state["quickTranslate"] = quick;
    }
    else if (name == "speechProvider" && QStringList{"auto", "openai", "groq", "gemini"}.contains(p.value("value").toString())) state["speechProvider"] = p.value("value");
    else if (name == "locale" && locales.contains(p.value("value").toString())) state["locale"] = p.value("value");
    else if (name == "route" && QStringList{"home", "chat", "translate", "dictionary", "settings", "utilities", "everywhere", "thermal", "interpret", "apps"}.contains(p.value("value").toString())) {
        auto shell = state.value("shell").toMap();
        if (!shell.contains("navigationCollapsed")) shell["navigationCollapsed"] = false;
        shell["lastRoute"] = p.value("value") == "settings" ? QVariant("home") : p.value("value");
        state["shell"] = shell;
    }
    else if (name == "navigation" && p.value("collapsed").metaType().id() == QMetaType::Bool && p.value("collapsed").toBool() != state.value("shell").toMap().value("navigationCollapsed").toBool()) {
        auto shell = state.value("shell").toMap(); shell["navigationCollapsed"] = p.value("collapsed"); state["shell"] = shell;
    }
    else if (name == "appearance") {
        auto appearance = state.value("appearance").toMap();
        const auto mode = p.value("mode", appearance.value("mode", "system")).toString();
        const auto size = p.value("textSize", appearance.value("textSize", "medium")).toString();
        const auto accent = p.value("accent", appearance.value("accent", "auto")).toString();
        if (modes.contains(mode) && sizes.contains(size) && QStringList{"auto", "violet", "pink", "teal", "green", "amber", "red"}.contains(accent)) {
            auto updated = defaultAppearance;
            updated.insert(Map{{"mode", mode}, {"textSize", size}, {"accent", accent}});
            state["appearance"] = updated;
        }
    } else if (name == "new") {
        // Earlier sessions of this feature that never got any work are not history (Swift newSession).
        const auto feature = state.value("feature").toString();
        for (qsizetype i = sessions.size(); i-- > 0;) {
            const auto old = sessions[i].toMap();
            if (old.value("feature") == feature && old.value("comparisonParent").toString().isEmpty() && !old.value("archived").toBool() && !hasWork(old) && old.value("title").toString().isEmpty() && running(tasks, old.value("id").toString()) < 0) sessions.removeAt(i);
        }
        sessions.prepend(freshSession(id, feature, state.value("defaultModel", "ollama:llama3.2")));
        active[state.value("feature").toString()] = id;
    } else if (name == "newDetached" && features.contains(p.value("feature").toString())) {
        auto next = freshSession(id, p.value("feature").toString()); next["draft"] = p.value("draft", "");
        for (const auto &key : {"model", "source", "target"}) next[key] = item.value(key, next.value(key));
        next["model"] = state.value("defaultModel", next.value("model"));
        sessions.append(next);
    } else if (name == "rename" && index >= 0 && isString(p.value("value"))) {
        // An emptied name falls back to the title the session got from its first question.
        const auto value = p.value("value").toString().trimmed().left(256); item["title"] = value.isEmpty() ? firstTitle(item) : value;
    } else if (name == "archive" && index >= 0 && p.value("value").metaType().id() == QMetaType::Bool) {
        const auto archived = p.value("value").toBool(); item["archived"] = archived;
        // When it was archived, for the archive's groups (Swift Session.archivedAt).
        if (archived && clock(p) > 0) item["archivedAt"] = clock(p); else item.remove("archivedAt");
        if (archived) cancelRunning(tasks, sessionID, clock(p));
        sessions[index] = item;
        if (archived && active.value(item.value("feature").toString()) == sessionID) {
            QString next;
            for (const auto &value : sessions) { const auto candidate = value.toMap(); if (candidate.value("feature") == item.value("feature") && !candidate.value("archived").toBool()) { next = candidate.value("id").toString(); break; } }
            if (next.isEmpty()) { sessions.append(freshSession(id, item.value("feature").toString(), state.value("defaultModel", "ollama:llama3.2"))); next = id; }
            active[item.value("feature").toString()] = next;
        }
    } else if (name == "draft" && index >= 0 && isString(p.value("value")) && item.value("draft") != p.value("value")) {
        if (item.value("feature") != "chat") {
            if (clearedOutput) *clearedOutput = !item.value("output").toString().isEmpty();
            cancelRunning(tasks, sessionID, clock(p));
            item["output"] = "";
        }
        item["draft"] = p.value("value"); item["revision"] = item.value("revision").toLongLong() + 1;
    } else if (name == "addImage" && index >= 0 && !item.value("archived").toBool() && QStringList{"chat", "translate"}.contains(item.value("feature").toString()) && !p.value("image").toMap().isEmpty() && item.value("images").toList().size() < (item.value("feature") == "translate" ? 1 : 4)) {
        if (item.value("feature") == "translate") { cancelRunning(tasks, sessionID, clock(p)); item["output"] = ""; }
        auto images = item.value("images").toList(); images.append(p.value("image")); item["images"] = images;
        item["revision"] = item.value("revision").toLongLong() + 1;
    } else if (name == "removeImage" && index >= 0) {
        if (item.value("feature") == "translate") { cancelRunning(tasks, sessionID, clock(p)); item["output"] = ""; }
        auto images = item.value("images").toList();
        for (qsizetype i = images.size(); i-- > 0;) if (images[i].toMap().value("id") == p.value("imageID")) images.removeAt(i);
        item["images"] = images; item["revision"] = item.value("revision").toLongLong() + 1;
    } else if (name == "carefulReasoning" && index >= 0 && item.value("feature") == "chat" && p.value("value").metaType().id() == QMetaType::Bool) {
        const bool enabled = p.value("value").toBool();
        item["carefulReasoning"] = enabled;
        if (enabled) item["reasoningEffort"] = "high";
        else if (item.value("reasoningEffort") == "high") item["reasoningEffort"] = "auto";
    } else if (name == "chatReasoning" && index >= 0 && item.value("feature") == "chat" && QStringList{"auto", "low", "medium", "high"}.contains(p.value("value").toString())) {
        item["reasoningEffort"] = p.value("value");
        item["carefulReasoning"] = p.value("value") == "high";
    } else if (name == "chatMode" && index >= 0 && item.value("feature") == "chat" && QStringList{"text", "web", "research", "image"}.contains(p.value("value").toString())) {
        item["chatMode"] = p.value("value");
    } else if (name == "systemPrompt" && index >= 0 && isString(p.value("value")) && p.value("value").toString().toUtf8().size() <= 32768) {
        item["systemPrompt"] = p.value("value");
    } else if (name == "reasoning" && index >= 0 && item.value("feature") == "translate" && QStringList{"auto", "low", "medium", "high"}.contains(p.value("value").toString())) {
        cancelRunning(tasks, sessionID, clock(p)); item["reasoningEffort"] = p.value("value"); item["revision"] = item.value("revision").toLongLong() + 1; item["output"] = "";
    } else if (name == "translationOptions" && index >= 0 && item.value("feature") == "translate" && QStringList{"general", "formal", "casual", "business", "technical", "natural"}.contains(p.value("style").toString()) && QStringList{"translate", "annotate", "phonetic", "rewrite"}.contains(p.value("mode").toString())) {
        cancelRunning(tasks, sessionID, clock(p)); item["translationStyle"] = p.value("style"); item["translationMode"] = p.value("mode"); item["revision"] = item.value("revision").toLongLong() + 1; item["output"] = "";
    } else if (name == "dictionaryContext" && index >= 0 && item.value("feature") == "dictionary" && isString(p.value("value")) && graphemeCount(p.value("value").toString()) <= dictionaryContextLimit && item.value("dictionaryContext").toString() != p.value("value").toString()) {
        // Same rule as draft: an unchanged context neither cancels work nor clears the entry.
        cancelRunning(tasks, sessionID, clock(p)); item["dictionaryContext"] = p.value("value");
        item["revision"] = item.value("revision").toLongLong() + 1; item["output"] = "";
    } else if (name == "favorite" && index >= 0 && item.value("feature") == "dictionary") {
        item["favorite"] = !item.value("favorite").toBool();
    } else if (name == "model" && index >= 0 && validModel(p.value("value").toString())) {
        if (item.value("archived").toBool() || !item.value("comparisonParent").toString().isEmpty()) return original;
        state["defaultModel"] = p.value("value");
        if (item.value("feature") == "chat" || (item.value("output").toString().isEmpty() && running(tasks, sessionID) < 0))
            item["model"] = p.value("value");
    }
    // Provider discovery moves sessions that have produced nothing to a model this device
    // can run. Unlike "model" it never schedules auto-translation (no provider charge).
    else if (name == "adoptModel" && state.value("defaultModel").isNull() && validModel(p.value("value").toString())) {
        const auto ids = p.value("sessionIDs").toStringList(); bool changed = false;
        for (auto &value : sessions) {
            auto session = value.toMap(); if (!ids.contains(session.value("id").toString())) continue;
            const bool running = std::any_of(tasks.cbegin(), tasks.cend(), [&](const QVariant &task) { return task.toMap().value("request").toMap().value("sessionID") == session.value("id") && task.toMap().value("status") == "running"; });
            if (running || !session.value("messages").toList().isEmpty() || !session.value("output").toString().isEmpty() || !session.value("comparisonParent").toString().isEmpty()) continue;
            session["model"] = p.value("value"); value = session; changed = true;
        }
        if (!changed) return original;
    }
    else if (name == "pair" && index >= 0 && sourceLanguage(p.value("source").toString()) && languages.contains(p.value("target").toString())) {
        cancelRunning(tasks, sessionID, clock(p)); item["source"] = p.value("source"); item["target"] = p.value("target");
        // Use as source and its Undo save the draft and language pair together.
        if (isString(p.value("draft"))) item["draft"] = p.value("draft");
        item["revision"] = item.value("revision").toLongLong() + 1; item["output"] = "";
    } else if (name == "submit" && index >= 0 && running(tasks, sessionID) < 0) {
        const auto feature = item.value("feature").toString();
        const auto draft = item.value("draft").toString();
        const bool acceptsImages = feature == "chat" || feature == "translate";
        const bool hasImages = acceptsImages && !item.value("images").toList().isEmpty();
        if (draft.trimmed().isEmpty() && !hasImages) return original;
        if (!inputFits(feature, draft, item.value("dictionaryContext").toString(), p.value("quickAI").toBool())) return original;
        if (feature == "chat" && p.value("quickAI").toBool()) item["draft"] = draft.trimmed();
        item["model"] = modelForNextRequest(state, item);
        // Freeze provider, language, revision and message context for this attempt.
        Map request{{"sessionID", sessionID}, {"locale", state.value("locale")}};
        for (const auto &key : {"feature", "model", "source", "target", "revision"}) request[key] = item.value(key);
        request["input"] = item.value("draft");
        if (item.contains("reasoningEffort")) request["reasoningEffort"] = item.value("reasoningEffort");
        request["translationStyle"] = item.value("translationStyle", "general"); request["translationMode"] = item.value("translationMode", "translate");
        if (item.contains("systemPrompt")) request["systemPrompt"] = item.value("systemPrompt");
        if (item.contains("carefulReasoning")) request["carefulReasoning"] = item.value("carefulReasoning");
        if (item.contains("chatMode")) request["chatMode"] = item.value("chatMode");
        if (item.contains("dictionaryContext")) request["dictionaryContext"] = item.value("dictionaryContext");
        List context;
        for (const auto &value : (item.value("feature") == "chat" ? item.value("messages").toList() : List{})) {
            const auto message = value.toMap();
            if (!message.value("text").toString().isEmpty() || !message.value("images").toList().isEmpty()) context.append(Map{{"role", message.value("role")}, {"content", message.value("text")}, {"images", message.value("images").toList()}});
        }
        context.append(Map{{"role", "user"}, {"content", item.value("draft")}, {"images", item.value("images").toList()}});
        request["messages"] = context;
        if (item.value("title").toString().isEmpty()) item["title"] = derivedTitle(item.value("draft").toString(), item.value("images").toList());
        if (item.value("feature") == "chat") {
            auto messages = item.value("messages").toList();
            messages.append(Map{{"id", id + "-user"}, {"role", "user"}, {"text", item.value("draft")}, {"images", item.value("images").toList()}});
            messages.append(Map{{"id", id}, {"role", "assistant"}, {"text", ""}});
            item["messages"] = messages; item["draft"] = ""; item["images"] = List{};
        } else { item["output"] = ""; item["messages"] = List{}; }
        Map started{{"id", id}, {"attemptID", attemptID}, {"attemptNumber", 1}, {"request", request}, {"status", "running"}, {"output", ""}};
        if (clock(p) > 0) started["started"] = clock(p);
        if (feature == "chat") releaseSettledContext(tasks, sessionID, {});
        tasks.prepend(started);
    } else if (name == "cancel" || name == "retry" || name == "receive") {
        const auto ti = find(tasks, p.value("taskID").toString());
        if (ti >= 0) {
            auto task = tasks[ti].toMap();
            const auto request = task.value("request").toMap();
            const auto si = find(sessions, request.value("sessionID").toString());
            auto target = si >= 0 ? sessions[si].toMap() : Map{};
            const auto parentIndex = find(sessions, target.value("comparisonParent").toString());
            const bool currentRevision = (request.value("feature") == "chat" || target.value("revision") == request.value("revision")) && (!target.contains("comparisonParent") || (parentIndex >= 0 && sessions[parentIndex].toMap().value("revision") == target.value("comparisonRevision")));
            if (name == "cancel" && task.value("status") == "running") task["status"] = "cancelled";
            // A finished chat answer can be regenerated while it is still the newest message (Swift canRetry).
            else if (name == "retry" && si >= 0 && !target.value("archived").toBool() && task.value("status") != "running" && (task.value("status") != "succeeded" || (request.value("feature") == "chat" && target.value("messages").toList().value(target.value("messages").toList().size() - 1).toMap().value("id") == task.value("id"))) && running(tasks, request.value("sessionID").toString()) < 0 && currentRevision) {
                if (!inputFits(request.value("feature").toString(), request.value("input").toString(),
                               request.value("dictionaryContext").toString(), p.value("quickAI").toBool())) return original;
                task["attemptID"] = attemptID; task["attemptNumber"] = task.value("attemptNumber", 1).toLongLong() + 1;
                if (request.value("feature") != "chat") target["model"] = request.value("model");
                task["status"] = "running"; task["output"] = ""; task.remove("errorCode"); task.remove("errorDetail"); setOutput(target, task.value("id").toString(), "");
                task.remove("finished"); if (clock(p) > 0) { task["started"] = clock(p); target["updated"] = clock(p); }
            } else if (name == "receive" && task.value("status") == "running" && task.value("attemptID") == p.value("attemptID")) {
                if (si < 0 || !currentRevision) task["status"] = "cancelled";
                else {
                    if (p.contains("usage")) {
                        auto usage = task.value("usage").toMap(); const auto delta = p.value("usage").toMap();
                        for (const auto &key : {QString("input"), QString("output")}) { const auto count = delta.value(key).toLongLong(); if (count >= 0 && count <= 1000000000) usage[key] = qMin<qint64>(1000000000, usage.value(key).toLongLong() + count); }
                        task["usage"] = usage;
                    }
                    if (p.contains("research")) task["research"] = p.value("research");
                    task["output"] = task.value("output").toString() + p.value("chunk").toString();
                    if (p.value("terminal") == "failed") {
                        task["errorCode"] = p.value("errorCode", "providerError");
                        // The provider's own explanation, shown under the localized error.
                        if (!p.value("errorDetail").toString().isEmpty()) task["errorDetail"] = p.value("errorDetail").toString().left(300); else task.remove("errorDetail");
                        // A refused or unusable answer to a request with images usually means the model cannot read images.
                        bool images = ImageTranslation::isImageRequest(request);
                        if (!images) for (const auto &message : request.value("messages").toList()) if (message.toMap().value("role") == "user") images = !message.toMap().value("images").toList().isEmpty(); // last user turn
                        if (images && request.value("chatMode") != "image" && QStringList{"providerRejected", "providerInvalidResponse"}.contains(task.value("errorCode").toString())) task["errorCode"] = "imageModelUnsupported";
                    }
                    setOutput(target, task.value("id").toString(), task.value("output").toString());
                    if (p.contains("images") && validImages(p.value("images")) && target.value("feature") == "chat") {
                        auto messages = target.value("messages").toList(); const auto mi = find(messages, task.value("id").toString());
                        if (mi >= 0) { auto message = messages[mi].toMap(); message["images"] = p.value("images"); messages[mi] = message; target["messages"] = messages; if (clock(p) > 0) target["updated"] = clock(p); }
                    }
                    if (p.value("terminal") == "succeeded" && ImageTranslation::isImageRequest(request) && !ImageTranslation::valid(task.value("output").toString())) { task["status"] = "failed"; task["errorCode"] = "imageModelUnsupported"; }
                    else if (p.value("terminal") == "succeeded" && request.value("feature") == "dictionary") {
                        // Models often fence the JSON despite the prompt; keep the JSON only.
                        const auto json = dictionaryJSON(task.value("output").toString());
                        task["output"] = json; setOutput(target, task.value("id").toString(), json);
                        task["status"] = validDictionary(json) ? "succeeded" : "failed";
                        // "No entry for this term" is its own outcome, with suggestions, not a broken reply.
                        if (!validDictionary(json)) task["errorCode"] = dictionarySuggestions(json).isValid() ? "dictionaryNotFound" : "providerInvalidResponse";
                    }
                    else if (p.value("terminal") == "succeeded" || p.value("terminal") == "failed") task["status"] = p.value("terminal");
                }
            }
            // When the attempt ended (seconds since 1970), for "1,4 giây" style durations.
            if (name != "retry" && task.value("status") != "running" && !task.contains("finished") && clock(p) > 0 && tasks[ti].toMap().value("status") == "running") task["finished"] = clock(p);
            tasks[ti] = task;
            if (si >= 0) { sessions[si] = target; if (si == index) item = target; }
        }
    }
    // Every edit of a session moves it up the history (Swift WorkbenchStore.edit), archiving included;
    // ignored commands must not change recency or trigger unnecessary persistence.
    static const QStringList edits{"draft", "submit", "rename", "pair", "dictionaryContext", "archive", "favorite", "model", "carefulReasoning", "chatReasoning", "chatMode", "systemPrompt", "reasoning", "translationOptions", "addImage", "removeImage"};
    if (index >= 0 && edits.contains(name) && clock(p) > 0 && (item != original.value("sessions").toList().value(index).toMap() || tasks != original.value("tasks").toList())) item["updated"] = clock(p);
    // New and navigate's smart reset can insert before the old index. Navigate never edits item.
    if (index >= 0 && name != "new" && name != "adoptModel" && name != "navigate") sessions[index] = item;
    if (name == "receive" && p.value("terminal") == "succeeded") {
        QString owner; for (const auto &value : tasks) { const auto task = value.toMap(); if (task.value("id") == p.value("taskID") && task.value("status") == "succeeded" && task.value("request").toMap().value("feature") == "dictionary") owner = task.value("request").toMap().value("sessionID").toString(); }
        const auto currentIndex = find(sessions, owner);
        if (currentIndex >= 0) {
            auto current = sessions[currentIndex].toMap(); bool favorite = current.value("favorite").toBool();
            const auto key = [](QString text) { return text.normalized(QString::NormalizationForm_C).toLower().simplified(); };
            for (qsizetype i = 0; i < sessions.size(); ++i) { if (i == currentIndex) continue; auto other = sessions[i].toMap();
                if (other.value("feature") == "dictionary" && !other.value("archived").toBool() && other.value("source") == current.value("source") && other.value("target") == current.value("target") && key(other.value("draft").toString()) == key(current.value("draft").toString()) && key(other.value("dictionaryContext").toString()) == key(current.value("dictionaryContext").toString()) && running(tasks, other.value("id").toString()) < 0) {
                    favorite = favorite || other.value("favorite").toBool(); other["archived"] = true; other["favorite"] = false; if (clock(p) > 0) other["archivedAt"] = clock(p); sessions[i] = other; if (active.value("dictionary") == other.value("id")) active["dictionary"] = current.value("id");
                }
            }
            current["favorite"] = favorite; sessions[currentIndex] = current;
        }
    }
    state["sessions"] = sessions; state["tasks"] = tasks; state["active"] = active;
    return state;
}
}
