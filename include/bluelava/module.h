/* SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Bryan Patrick Coleman
 */

#ifndef BLUELAVA_MODULE_H
#define BLUELAVA_MODULE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define BLUELAVA_MODULE_ABI_VERSION 1u
#define BLUELAVA_MODULE_ENTRY "bluelava_module_entry"

typedef enum bluelava_module_environment_flag {
    BLUELAVA_MODULE_ENV_CLIENT = 1u << 0,
    BLUELAVA_MODULE_ENV_SERVER = 1u << 1,
    BLUELAVA_MODULE_ENV_HEADLESS = 1u << 2,
    BLUELAVA_MODULE_ENV_DESIGNER = 1u << 3,
    BLUELAVA_MODULE_ENV_SHARED = 1u << 4
} bluelava_module_environment_flag;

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

typedef enum bluelava_property_kind {
    BLUELAVA_PROPERTY_BOOLEAN = 0,
    BLUELAVA_PROPERTY_SIGNED_INTEGER = 1,
    BLUELAVA_PROPERTY_UNSIGNED_INTEGER = 2,
    BLUELAVA_PROPERTY_FLOATING_POINT = 3,
    BLUELAVA_PROPERTY_STRING = 4,
    BLUELAVA_PROPERTY_ENUMERATION = 5
} bluelava_property_kind;

typedef struct bluelava_property_value {
    uint32_t kind;
    bool boolean_value;
    int64_t signed_value;
    uint64_t unsigned_value;
    double floating_value;
    const char* string_value;
} bluelava_property_value;

typedef struct bluelava_property_descriptor {
    const char* identifier;
    const char* name;
    uint32_t value_kind;
    size_t size;
    size_t alignment;
    bool readable;
    bool writable;
    bool editable;
    bool has_minimum;
    double minimum;
    bool has_maximum;
    double maximum;
} bluelava_property_descriptor;

typedef int (*bluelava_property_read_fn)(void* instance,
    const char* identifier, bluelava_property_value* out_value);
typedef int (*bluelava_property_write_fn)(void* instance,
    const char* identifier, const bluelava_property_value* value);
typedef int (*bluelava_property_validate_fn)(const void* instance,
    const bluelava_property_value* value);

typedef struct bluelava_type_descriptor {
    uint32_t structure_size;
    const char* identifier;
    const char* display_name;
    const char* owning_module;
    uint32_t category;
    uint32_t type_version;
    size_t size;
    size_t alignment;
    const bluelava_property_descriptor* properties;
    size_t property_count;
    bluelava_property_read_fn read;
    bluelava_property_write_fn write;
    bluelava_property_validate_fn validate;
} bluelava_type_descriptor;

struct bluelava_module_host {
    uint32_t structure_size;
    void* host_context;
    bluelava_module_version (*get_engine_version)(void* host_context);
    uint32_t (*get_execution_environment)(void* host_context);
    bluelava_module_status (*set_domain_state)(void* host_context,
        void* domain, const char* module_identifier, void* state);
    void* (*get_domain_state)(void* host_context,
        void* domain, const char* module_identifier);
    void (*release_domain_state)(void* host_context,
        void* domain, const char* module_identifier);
    bluelava_module_status (*register_type)(void* host_context,
        const bluelava_type_descriptor* descriptor);
    bluelava_module_status (*unregister_type)(void* host_context,
        const char* type_identifier);
    bluelava_module_status (*attach_component)(void* host_context,
        void* domain, uint64_t entity_id, const char* type_identifier,
        const void* initial_data, size_t data_size);
    void* (*get_component)(void* host_context,
        void* domain, uint64_t entity_id, const char* type_identifier);
    bluelava_module_status (*remove_component)(void* host_context,
        void* domain, uint64_t entity_id, const char* type_identifier);
};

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
