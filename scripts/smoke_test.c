#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <dlfcn.h>
#endif

typedef struct OrtEnv OrtEnv;
typedef struct OrtStatus OrtStatus;

typedef struct OrtApi {
    OrtStatus* (*CreateStatus)(int code, const char* msg);
    int (*GetErrorCode)(const OrtStatus* status);
    const char* (*GetErrorMessage)(const OrtStatus* status);
    OrtStatus* (*CreateEnv)(int log_severity_level, const char* logid, OrtEnv** out);
    void (*CreateEnvWithCustomLogger)(void);
    void (*EnableTelemetryEvents)(void);
    void (*DisableTelemetryEvents)(void);
    void (*CreateSession)(void);
    void (*CreateSessionFromArray)(void);
    void (*Run)(void);
    void (*CreateSessionOptions)(void);
    void (*SetOptimizedModelFilePath)(void);
    void (*CloneSessionOptions)(void);
    void (*SetSessionExecutionMode)(void);
    void (*EnableProfiling)(void);
    void (*DisableProfiling)(void);
    void (*EnableMemPattern)(void);
    void (*DisableMemPattern)(void);
    void (*EnableCpuMemArena)(void);
    void (*DisableCpuMemArena)(void);
    void (*SetSessionLogId)(void);
    void (*SetSessionLogVerbosityLevel)(void);
    void (*SetSessionLogSeverityLevel)(void);
    void (*SetSessionGraphOptimizationLevel)(void);
    void (*SetIntraOpNumThreads)(void);
    void (*SetInterOpNumThreads)(void);
    void (*CreateCustomOpDomain)(void);
    void (*CustomOpDomain_Add)(void);
    void (*AddCustomOpDomain)(void);
    void (*RegisterCustomOpsLibrary)(void);
    void (*SessionGetInputCount)(void);
    void (*SessionGetOutputCount)(void);
    void (*SessionGetOverridableInitializerCount)(void);
    void (*SessionGetInputTypeInfo)(void);
    void (*SessionGetOutputTypeInfo)(void);
    void (*SessionGetOverridableInitializerTypeInfo)(void);
    void (*SessionGetInputName)(void);
    void (*SessionGetOutputName)(void);
    void (*SessionGetOverridableInitializerName)(void);
    void (*CreateRunOptions)(void);
    void (*RunOptionsSetRunLogVerbosityLevel)(void);
    void (*RunOptionsSetRunLogSeverityLevel)(void);
    void (*RunOptionsSetRunTag)(void);
    void (*RunOptionsGetRunLogVerbosityLevel)(void);
    void (*RunOptionsGetRunLogSeverityLevel)(void);
    void (*RunOptionsGetRunTag)(void);
    void (*RunOptionsSetTerminate)(void);
    void (*RunOptionsUnsetTerminate)(void);
    void (*CreateTensorAsOrtValue)(void);
    void (*CreateTensorWithDataAsOrtValue)(void);
    void (*IsTensor)(void);
    void (*GetTensorMutableData)(void);
    void (*FillStringTensor)(void);
    void (*GetStringTensorDataLength)(void);
    void (*GetStringTensorContent)(void);
    void (*CastTypeInfoToTensorInfo)(void);
    void (*GetOnnxTypeFromTypeInfo)(void);
    void (*CreateTensorTypeAndShapeInfo)(void);
    void (*SetTensorElementType)(void);
    void (*SetDimensions)(void);
    void (*GetTensorElementType)(void);
    void (*GetDimensionsCount)(void);
    void (*GetDimensions)(void);
    void (*GetSymbolicDimensions)(void);
    void (*GetTensorShapeElementCount)(void);
    void (*GetTensorTypeAndShapeInfo)(void);
    void (*GetTypeInfo)(void);
    void (*GetValueType)(void);
    void (*CreateMemoryInfo)(void);
    void (*CreateCpuMemoryInfo)(void);
    void (*CompareMemoryInfo)(void);
    void (*MemoryInfoGetName)(void);
    void (*MemoryInfoGetId)(void);
    void (*MemoryInfoGetMemType)(void);
    void (*MemoryInfoGetType)(void);
    void (*AllocatorAlloc)(void);
    void (*AllocatorFree)(void);
    void (*AllocatorGetInfo)(void);
    void (*GetAllocatorWithDefaultOptions)(void);
    void (*AddFreeDimensionOverride)(void);
    void (*GetValue)(void);
    void (*GetValueCount)(void);
    void (*CreateValue)(void);
    void (*CreateOpaqueValue)(void);
    void (*GetOpaqueValue)(void);
    void (*KernelInfoGetAttribute_float)(void);
    void (*KernelInfoGetAttribute_int64)(void);
    void (*KernelInfoGetAttribute_string)(void);
    void (*KernelContext_GetInputCount)(void);
    void (*KernelContext_GetOutputCount)(void);
    void (*KernelContext_GetInput)(void);
    void (*KernelContext_GetOutput)(void);
    void (*ReleaseEnv)(OrtEnv* input);
    void (*ReleaseStatus)(OrtStatus* input);
} OrtApi;

typedef struct OrtApiBase {
    const OrtApi* (*GetApi)(uint32_t version);
    const char* (*GetVersionString)(void);
} OrtApiBase;

typedef const OrtApiBase* (*OrtGetApiBaseFn)(void);

int main(int argc, char** argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s <path-to-onnxruntime-shared-lib>\n", argv[0]);
        return 2;
    }

    const char* lib_path = argv[1];
    OrtGetApiBaseFn get_api_base = NULL;

#ifdef _WIN32
    HMODULE mod = LoadLibraryA(lib_path);
    if (!mod) {
        fprintf(stderr, "LoadLibraryA failed for %s (err=%lu)\n", lib_path, (unsigned long)GetLastError());
        return 1;
    }
    get_api_base = (OrtGetApiBaseFn)GetProcAddress(mod, "OrtGetApiBase");
#else
    void* mod = dlopen(lib_path, RTLD_NOW);
    if (!mod) {
        fprintf(stderr, "dlopen failed for %s: %s\n", lib_path, dlerror());
        return 1;
    }
    get_api_base = (OrtGetApiBaseFn)dlsym(mod, "OrtGetApiBase");
#endif

    if (!get_api_base) {
        fprintf(stderr, "OrtGetApiBase symbol not found\n");
        return 1;
    }

    const OrtApiBase* base = get_api_base();
    if (!base || !base->GetApi || !base->GetVersionString) {
        fprintf(stderr, "OrtGetApiBase returned invalid struct\n");
        return 1;
    }

    printf("ORT version string: %s\n", base->GetVersionString());
    const OrtApi* api = base->GetApi(22);
    if (!api) {
        fprintf(stderr, "GetApi(22) returned NULL\n");
        return 1;
    }

    OrtEnv* env = NULL;
    OrtStatus* st = api->CreateEnv(3 /* ORT_LOGGING_LEVEL_ERROR */, "texocr-ort-smoke", &env);
    if (st != NULL) {
        fprintf(stderr, "CreateEnv failed: %s\n", api->GetErrorMessage ? api->GetErrorMessage(st) : "unknown");
        if (api->ReleaseStatus) api->ReleaseStatus(st);
        return 1;
    }
    api->ReleaseEnv(env);
    printf("Smoke test PASSED (ORT_API_VERSION=22)\n");
    return 0;
}
