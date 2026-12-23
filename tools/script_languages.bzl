"""Sulfur script language adapters available to targets that run or package game scripts."""

SCRIPT_LANGUAGE_RUNFILES = [
    "@sulfur_sdk//:sulfur_embed_javascript_runfiles",
    "@sulfur_sdk//:sulfur_embed_webassembly_runfiles",
] + select({
    "@platforms//os:windows": [],
    "//conditions:default": [
        "@sulfur_sdk//:sulfur_embed_java_runfiles",
        "@sulfur_sdk//:sulfur_embed_python_runfiles",
    ],
})
