#include <android/choreographer.h>
#include <jni.h>
#include <stdlib.h>

// AChoreographer calls back on the same looper thread that posted the request.
typedef struct {
    JNIEnv *env;
    jobject request;
    jmethodID deliver;
} Pulse;

static void on_vsync(const AChoreographerFrameCallbackData *data, void *context) {
    Pulse *pulse = context;
    JNIEnv *env = pulse->env;
    if (__builtin_available(android 33, *)) {
        size_t index = AChoreographerFrameCallbackData_getPreferredFrameTimelineIndex(data);
        jlong id = AChoreographerFrameCallbackData_getFrameTimelineVsyncId(data, index);
        jlong deadline = AChoreographerFrameCallbackData_getFrameTimelineDeadlineNanos(data, index);
        jlong start = AChoreographerFrameCallbackData_getFrameTimeNanos(data);
        (*env)->CallVoidMethod(env, pulse->request, pulse->deliver, id, start, deadline);
    }
    (*env)->DeleteGlobalRef(env, pulse->request);
    free(pulse);
}

JNIEXPORT void JNICALL
Java_com_inkpage_reader_ScrollStart_postVsync(JNIEnv *env, jclass type, jobject request) {
    if (__builtin_available(android 33, *)) {
        AChoreographer *clock = AChoreographer_getInstance();
        if (!clock) return;
        jclass cls = (*env)->GetObjectClass(env, request);
        jmethodID deliver = (*env)->GetMethodID(env, cls, "deliver", "(JJJ)V");
        if (!deliver) return;
        Pulse *pulse = malloc(sizeof(*pulse));
        if (!pulse) return;
        *pulse = (Pulse){env, (*env)->NewGlobalRef(env, request), deliver};
        if (!pulse->request) {
            free(pulse);
            return;
        }
        AChoreographer_postVsyncCallback(clock, on_vsync, pulse);
    }
}
