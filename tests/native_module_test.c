/* SPDX-License-Identifier: MIT
 * Copyright (c) 2026 Bryan Patrick Coleman
 */

#include <stddef.h>
#include <stdint.h>
#include "bluelava/module.h"

static uint64_t c_module_counter;
static struct c_module_instance { uint64_t counter; } c_module_instance;

static bluelava_module_status c_create(bluelava_module_host* host,
    bluelava_module_instance** instance, bluelava_module_error* error)
{
    (void)host;
    if (instance == NULL) return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    c_module_counter = 0;
    *instance = (bluelava_module_instance*)&c_module_instance;
    if (error != NULL) error->code = 0;
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_initialize(bluelava_module_instance* instance,
    bluelava_module_error* error)
{
    (void)instance;
    (void)error;
    c_module_counter = 1;
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_start(bluelava_module_instance* instance,
    bluelava_module_error* error)
{
    (void)instance;
    (void)error;
    c_module_counter += 1;
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static bluelava_module_status c_execute(bluelava_module_instance* instance,
    uint64_t delta_nanoseconds, bluelava_module_error* error)
{
    (void)instance;
    (void)error;
    c_module_counter += delta_nanoseconds;
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

static void c_shutdown(bluelava_module_instance* instance)
{
    (void)instance;
    c_module_counter = 0;
}

static void c_destroy(bluelava_module_instance* instance)
{
    (void)instance;
    c_module_counter = UINT64_MAX;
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
    4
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

static bluelava_module_status c_entry(bluelava_module_entry_info* out_info,
    bluelava_module_error* error)
{
    if (out_info == NULL) return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    if (out_info->structure_size != sizeof(*out_info))
        return BLUELAVA_MODULE_STATUS_INVALID_ARGUMENT;
    out_info->abi_version = BLUELAVA_MODULE_ABI_VERSION;
    out_info->descriptor = &c_descriptor;
    out_info->lifecycle = &c_lifecycle;
    out_info->domain_lifecycle = NULL;
    if (error != NULL) error->code = 0;
    return BLUELAVA_MODULE_STATUS_SUCCESS;
}

__attribute__((visibility("default")))
bluelava_module_status bluelava_module_entry(bluelava_module_entry_info* out_info,
    bluelava_module_error* error)
{
    return c_entry(out_info, error);
}
