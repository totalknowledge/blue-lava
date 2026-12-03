/* SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Bryan Patrick Coleman
 */

#ifndef BLUELAVA_MODULE_H
#define BLUELAVA_MODULE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define BLUELAVA_MODULE_ABI_VERSION 1u
#define BLUELAVA_MODULE_ENTRY "bluelava_module_entry"

typedef struct bluelava_module_host bluelava_module_host;
typedef struct bluelava_module_instance bluelava_module_instance;

typedef enum bluelava_module_status {
    BLUELAVA_MODULE_STATUS_SUCCESS = 0,
    BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT = 1,
    BLUELAVA_MODULE_STATUS_UNSUPPORTED_ABI = 2,
    BLUELAVA_MODULE_STATUS_INVALID_DESCRIPTOR = 3,
    BLUELAVA_MODULE_STATUS_INITIALIZATION_FAILED = 4,
    BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE = 5
} bluelava_module_status;

typedef struct bluelava_module_version {
    uint32_t major;
    uint32_t minor;
    uint32_t patch;
} bluelava_module_version;

typedef struct bluelava_module_descriptor {
    uint32_t structure_size;
    const char* identifier;
    const char* display_name;
    const char* description;
    bluelava_module_version version;
    bluelava_module_version engine_minimum;
    bluelava_module_version engine_maximum;
    const char* const* required_dependencies;
    size_t required_dependency_count;
    const char* const* optional_dependencies;
    size_t optional_dependency_count;
    const char* const* provided_capabilities;
    size_t provided_capability_count;
    uint32_t execution_environment_mask;
} bluelava_module_descriptor;

typedef struct bluelava_module_error {
    int32_t code;
    const char* message;
} bluelava_module_error;

typedef struct bluelava_module_domain_lifecycle {
    uint32_t structure_size;
    bluelava_module_status (*initialize)(bluelava_module_instance* instance,
        void* domain, bluelava_module_error* error);
    bluelava_module_status (*start)(bluelava_module_instance* instance,
        void* domain, bluelava_module_error* error);
    bluelava_module_status (*pause)(bluelava_module_instance* instance,
        void* domain, bluelava_module_error* error);
    bluelava_module_status (*resume)(bluelava_module_instance* instance,
        void* domain, bluelava_module_error* error);
    void (*stop)(bluelava_module_instance* instance,
        void* domain);
    void (*destroy)(bluelava_module_instance* instance,
        void* domain);
    bluelava_module_status (*fixed_update)(bluelava_module_instance* instance,
        void* domain, uint64_t delta_nanoseconds, bluelava_module_error* error);
    bluelava_module_status (*variable_update)(bluelava_module_instance* instance,
        void* domain, uint64_t delta_nanoseconds, bluelava_module_error* error);
} bluelava_module_domain_lifecycle;

typedef struct bluelava_module_lifecycle {
    uint32_t structure_size;
    bluelava_module_status (*create)(bluelava_module_host* host,
        bluelava_module_instance** instance, bluelava_module_error* error);
    bluelava_module_status (*initialize)(bluelava_module_instance* instance,
        bluelava_module_error* error);
    bluelava_module_status (*start)(bluelava_module_instance* instance,
        bluelava_module_error* error);
    bluelava_module_status (*execute)(bluelava_module_instance* instance,
        uint64_t delta_nanoseconds, bluelava_module_error* error);
    void (*shutdown)(bluelava_module_instance* instance);
    void (*destroy)(bluelava_module_instance* instance);
} bluelava_module_lifecycle;

typedef struct bluelava_module_entry_info {
    uint32_t structure_size;
    uint32_t abi_version;
    const bluelava_module_descriptor* descriptor;
    const bluelava_module_lifecycle* lifecycle;
    const bluelava_module_domain_lifecycle* domain_lifecycle;
} bluelava_module_entry_info;

typedef bluelava_module_status (*bluelava_module_entry_fn)(
    bluelava_module_entry_info* out_info,
    bluelava_module_error* error);

#ifdef __cplusplus
}
#endif

#endif
