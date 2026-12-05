# Sulfur request 008: per-document script permission for composed X3D documents

## Requested by

Blue Lava, for its embedded document script trust tier (ARCHITECTURE.md AD-22).

## Need

Blue Lava enables or disables scripts embedded in documents per document origin, or globally, from settings in the user's preferences database, with a `--no-scripts` override. Scripts that are enabled still run only in Sulfur's worker sandbox, under the `sulfur_execution_policy` Blue Lava passes to `sulfur_x3d_runtime_enable_scripts`.

For the root document this already works: Blue Lava knows the document's origin and sets `sulfur_x3d_config.enable_scripts` before loading it.

For documents composed into it, Blue Lava cannot decide per origin. An `Inline` child, or an external `Script` source (`sulfur_x3d_inline_job_is_script`), is loaded through `sulfur_x3d_inline_job_load(job, config)`. The job does not expose the URLs it will resolve, and resolution happens inside that call. Blue Lava must choose `enable_scripts` before it knows which document the job loads. The only alternatives are to:

- apply the root document's decision to every composed document, which ignores per-origin settings, or
- disable scripts in every composed document, which breaks documents the user enabled.

## Proposed capability

Either of these would let Blue Lava apply its policy per document without Sulfur knowing about Blue Lava's trust tiers.

1. Expose an inline job's candidate URLs before loading:

   ```c
   sulfur_status sulfur_x3d_inline_job_urls(const sulfur_x3d_inline_job *job,
       const char *const **urls, size_t *url_count);
   ```

   Because an `Inline` may fall back through several URLs, Sulfur would also need to report which URL was actually resolved, so the decision matches the document that loaded.

2. Alternatively, add a permission callback to `sulfur_x3d_config`, called once per resolved document (root, inline or script source) before any of its scripts are compiled:

   ```c
   bool (*allow_scripts)(const char *resolved_url, void *user);
   void *allow_scripts_user;
   ```

   A false result would treat that document as if `enable_scripts` were false, with a `SULFUR_X3D_DIAGNOSTIC_SCRIPT_PERMISSION` diagnostic.

Option 2 is preferred, because it covers URL fallback and script sources with one decision point.

## Ownership

The sandbox, the script runtimes and X3D composition stay in Sulfur. Blue Lava owns only the decision of which origins may run scripts. Blue Lava makes no change to Sulfur for this.
