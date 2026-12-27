// The app side of the core: callbacks into Kotlin (org.orcaport.mobile.engine.Host).
#pragma once
#ifdef __ANDROID__
#include <jni.h>
#endif
#include <functional>
#include <string>
#include <nlohmann/json.hpp>

namespace orca {

using json = nlohmann::json;

class Host
{
public:
#ifdef __ANDROID__
    static void attach(JavaVM *vm, jobject host);   // host: global ref, kept for the process lifetime
#else
    // iOS: the Objective-C++ bridge receives the events (Core/ios/Host_apple.mm)
    using EventSink = std::function<void(const std::string &kind, const json &data)>;
    static void set_event_sink(EventSink sink);
    // round 5: questions wait for the app's answer once it opts in (OCEngine setAnswersQuestions:). Off: every
    // question gets {} at once (rounds 2-4, the core tests). Turning it off answers every waiting question with {}.
    static void set_answers_questions(bool on);
    // the app's answer to the question with this id (any thread); false if no such question waits
    static bool answer(long long id, const json &answer);
    // how many questions wait right now (the bridge holds back viewport calls that take the engine lock meanwhile)
    static int questions_waiting();
    // called (on the answering thread) when the last waiting question has its answer
    static void set_idle_callback(std::function<void()> cb);
#endif

    // An event for the UI (progress, notifications, state changes). Any thread.
    static void event(const std::string &kind, const json &data);
    // A modal question; blocks the calling thread until the user answers. Returns the chosen button id.
    static json ask(const json &request);
    static void log(const std::string &msg);

#ifdef __ANDROID__
private:
    static JNIEnv *env();
#endif
};

} // namespace orca
