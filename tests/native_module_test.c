/* SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Bryan Patrick Coleman
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "bluelava/module.h"

struct c_counter_component {
    int64_t counter;
};

struct c_module_instance {
    bluelava_module_host* host;
    uint64_t counter;
    uint64_t domain_ticks;
    bool type_registered;
};

static struct c_module_instance g_instance;
static uint64_t g_domain_token;

static int c_prop_read(void* instance, const char* identifier,
    bluelava_property_value* out_value)
{
    if (instance == NULL || identifier == NULL || out_value == NULL) {
        return 0;
    }
    if (strcmp(identifier, "counter") != 0) {
        return 0;
    }
    const struct c_counter_component* comp = (const struct c_counter_component*)instance;
    memset(out_value, 0, sizeof(*out_value));
    out_value->kind = BLUELAVA_PROPERTY_SIGNED_INTEGER;
    out_value->signed_value = comp->counter;
    return 1;
}

static int c_prop_write(void* instance, const char* identifier,
    const bluelava_property_value* value)
{
    if (instance == NULL || identifier == NULL || value == NULL) {
        return 0;
    }
    if (strcmp(identifier, "counter") != 0 ||
        value->kind != BLUELAVA_PROPERTY_SIGNED_INTEGER) {
        return 0;
    }
    struct c_counter_component* comp = (struct c_counter_component*)instance;
    comp->counter = value->signed_value;
    return 1;
}

static const bluelava_property_descriptor c_counter_properties[] = {
    {
        "counter",
        "Counter",
        BLUELAVA_PROPERTY_SIGNED_INTEGER,
        sizeof(int64_t),
        _Alignof(int64_t),
        true,
        true,
        true,
        true,
        0.0,
        true,
        1000.0
    }
};

static const bluelava_type_descriptor c_counter_type = {
    sizeof(bluelava_type_descriptor),
    "bluelava.test.native-c.counter",
    "Native Counter",
    "bluelava.test.native-c",
    0u,
    1u,
    sizeof(struct c_counter_component),
    _Alignof(struct c_counter_component),
    c_counter_properties,
    1u,
    c_prop_read,
    c_prop_write,
    NULL
};

static bluelava_module_status c_create(bluelava_module_host* host,
    bluelava_module_instance** instance, bluelava_module_error* error)
{
    if (instance == NULL) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    memset(&g_instance, 0, sizeof(g_instance));
    g_instance.host = host;
    if (host != NULL && host->get_engine_version != NULL) {
        bluelava_module_version ver = host->get_engine_version(host->host_context);
        if (ver.major == 0 && ver.minor == 0 && ver.patch == 0) {
            return BLUELAVA_MODULE_STATUS_UNSUPPORTED_ABI;
        }
    }
    *instance = (bluelava_module_instance*)&g_instance;
    if (error != NULL) {
        error->code = 0;
        error->message = NULL;
    }
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_initialize(bluelava_module_instance* raw,
    bluelava_module_error* error)
{
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst == NULL) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    inst->counter = 1;
    if (inst->host != NULL && inst->host->register_type != NULL) {
        bluelava_module_status st = inst->host->register_type(
            inst->host->host_context, &c_counter_type);
        if (st != BLUELAVA_MODULE_STATUS_SUCCESS) {
            if (error != NULL) {
                error->code = (int32_t)st;
                error->message = "failed to register native type";
            }
            return st;
        }
        inst->type_registered = true;
    }
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_start(bluelava_module_instance* raw,
    bluelava_module_error* error)
{
    (void)error;
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst == NULL) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    inst->counter += 1;
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_execute(bluelava_module_instance* raw,
    uint64_t delta_nanoseconds, bluelava_module_error* error)
{
    (void)error;
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst == NULL) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    inst->counter += delta_nanoseconds;
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static void c_shutdown(bluelava_module_instance* raw)
{
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst != NULL) {
        if (inst->type_registered && inst->host != NULL &&
            inst->host->unregister_type != NULL) {
            (void)inst->host->unregister_type(inst->host->host_context,
                c_counter_type.identifier);
            inst->type_registered = false;
        }
        inst->counter = 0;
    }
}

static void c_destroy(bluelava_module_instance* raw)
{
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst != NULL) {
        inst->counter = UINT64_MAX;
        inst->host = NULL;
    }
}

static bluelava_module_status c_domain_init(bluelava_module_instance* raw,
    void* domain, bluelava_module_error* error)
{
    (void)error;
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst == NULL || domain == NULL) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    g_domain_token = 100;
    if (inst->host != NULL && inst->host->set_domain_state != NULL) {
        return inst->host->set_domain_state(inst->host->host_context, domain,
            "bluelava.test.native-c", &g_domain_token);
    }
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_domain_start(bluelava_module_instance* raw,
    void* domain, bluelava_module_error* error)
{
    (void)error;
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst == NULL || domain == NULL) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    if (inst->host != NULL && inst->host->get_domain_state != NULL) {
        uint64_t* state = (uint64_t*)inst->host->get_domain_state(
            inst->host->host_context, domain, "bluelava.test.native-c");
        if (state == NULL || *state != 100) {
            return BLUELAVA_MODULE_STATUS_RUNTIME_FAILURE;
        }
        *state += 1;
    }
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_domain_pause(bluelava_module_instance* raw,
    void* domain, bluelava_module_error* error)
{
    (void)raw;
    (void)domain;
    (void)error;
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_domain_resume(bluelava_module_instance* raw,
    void* domain, bluelava_module_error* error)
{
    (void)raw;
    (void)domain;
    (void)error;
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static void c_domain_stop(bluelava_module_instance* raw, void* domain)
{
    (void)raw;
    (void)domain;
}

static void c_domain_destroy(bluelava_module_instance* raw, void* domain)
{
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst != NULL && domain != NULL && inst->host != NULL &&
        inst->host->release_domain_state != NULL) {
        inst->host->release_domain_state(inst->host->host_context, domain,
            "bluelava.test.native-c");
    }
}

static bluelava_module_status c_domain_fixed_update(bluelava_module_instance* raw,
    void* domain, uint64_t delta_nanoseconds, bluelava_module_error* error)
{
    (void)error;
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst == NULL) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    inst->domain_ticks += delta_nanoseconds;
    if (domain != NULL && inst->host != NULL && inst->host->get_component != NULL) {
        struct c_counter_component* comp = (struct c_counter_component*)
            inst->host->get_component(inst->host->host_context, domain, 1u,
                "bluelava.test.native-c.counter");
        if (comp != NULL) {
            comp->counter += (int64_t)delta_nanoseconds;
        }
    }
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_domain_variable_update(bluelava_module_instance* raw,
    void* domain, uint64_t delta_nanoseconds, bluelava_module_error* error)
{
    (void)error;
    struct c_module_instance* inst = (struct c_module_instance*)raw;
    if (inst == NULL || domain == NULL) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    inst->domain_ticks += delta_nanoseconds;
    if (inst->host != NULL && inst->host->get_domain_state != NULL) {
        uint64_t* state = (uint64_t*)inst->host->get_domain_state(
            inst->host->host_context, domain, "bluelava.test.native-c");
        if (state != NULL) {
            *state += delta_nanoseconds;
        }
    }
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static const char* c_required_dependencies[] = {NULL};
static const char* c_optional_dependencies[] = {NULL};
static const char* c_capabilities[] = {"native-test"};

static const bluelava_module_descriptor c_descriptor = {
    sizeof(bluelava_module_descriptor),
    "bluelava.test.native-c",
    "Native C Test Module",
    "C-compatible native module ABI test fixture",
    {1, 0, 0},
    {0, 1, 0},
    {0, 0, 0},
    c_required_dependencies,
    0,
    c_optional_dependencies,
    0,
    c_capabilities,
    1,
    BLUELAVA_MODULE_ENV_HEADLESS | BLUELAVA_MODULE_ENV_SHARED
};

static const bluelava_module_lifecycle c_lifecycle = {
    sizeof(bluelava_module_lifecycle),
    c_create,
    c_initialize,
    c_start,
    c_execute,
    c_shutdown,
    c_destroy
};

static const bluelava_module_domain_lifecycle c_domain_lifecycle = {
    sizeof(bluelava_module_domain_lifecycle),
    c_domain_init,
    c_domain_start,
    c_domain_pause,
    c_domain_resume,
    c_domain_stop,
    c_domain_destroy,
    c_domain_fixed_update,
    c_domain_variable_update
};

static bluelava_module_status c_entry(bluelava_module_entry_info* out_info,
    bluelava_module_error* error)
{
    if (out_info == NULL) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    if (out_info->structure_size != sizeof(*out_info)) {
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    }
    out_info->abi_version = BLUELAVA_MODULE_ABI_VERSION;
    out_info->descriptor = &c_descriptor;
    out_info->lifecycle = &c_lifecycle;
    out_info->domain_lifecycle = &c_domain_lifecycle;
    if (error != NULL) {
        error->code = 0;
        error->message = NULL;
    }
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

#ifdef _WIN32
__declspec(dllexport)
#else
__attribute__((visibility("default")))
#endif
bluelava_module_status bluelava_module_entry(bluelava_module_entry_info* out_info,
    bluelava_module_error* error)
{
    return c_entry(out_info, error);
}
