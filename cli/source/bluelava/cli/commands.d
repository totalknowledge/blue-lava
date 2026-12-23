// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cli.commands;

import bluelava.cli.options;
import bluelava.cli.runtime_locator;
import bluelava.cooking;
import bluelava.core.manifest : ContentPackageKind, GameManifest;
import bluelava.core.module_descriptors : BlueLavaEngineVersion;
import bluelava.core.scripting : scriptWorkerPathEnvironment;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.array : join;
import std.conv : to;
import std.file : exists, isDir, isFile, isSymlink, readText;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath;
import std.process : Config, environment, spawnProcess, wait;
import std.stdio : stderr, writeln;
import std.string : indexOf, toLower;

private string engineVersionString()
{
    return BlueLavaEngineVersion.major.to!string ~ "." ~
        BlueLavaEngineVersion.minor.to!string ~ "." ~
        BlueLavaEngineVersion.patch.to!string;
}

private void printDiagnostics(const CookDiagnostic[] diagnostics)
{
    foreach (ref d; diagnostics)
    {
        string level = d.isError ? "error" : "warning";
        if (d.packageIdentifier.length != 0 && d.sourcePath.length != 0)
        {
            stderr.writeln("bluelavacli: ", level, ": [", d.packageIdentifier, "] ",
                d.sourcePath, ": ", d.message);
        }
        else if (d.sourcePath.length != 0)
        {
            stderr.writeln("bluelavacli: ", level, ": ", d.sourcePath, ": ", d.message);
        }
        else
        {
            stderr.writeln("bluelavacli: ", level, ": ", d.message);
        }
    }
}

private CookOptions buildCookOptions(const CliOptions options, const CliRuntimeLocator locator,
    string explicitBuildDir = null)
{
    CookOptions cookOpts;
    cookOpts.forceRecook = options.force;
    cookOpts.buildRootOverride = explicitBuildDir.length != 0 ? explicitBuildDir : options.buildDir;
    cookOpts.gameDatabaseNameOverride = options.gameDatabaseName;
    foreach (k, v; options.expansionDatabaseNames)
    {
        cookOpts.expansionDatabaseNameOverrides[k] = v;
    }
    foreach (k, v; options.modDatabaseNames)
    {
        cookOpts.modDatabaseNameOverrides[k] = v;
    }
    locator.findShaderTools(cookOpts.shaderCompilerPath, cookOpts.spirvValidatorPath);
    return cookOpts;
}

private bool isPathSameOrAncestor(string candidate, string target)
{
    string normCand = buildNormalizedPath(absolutePath(candidate));
    string normTarget = buildNormalizedPath(absolutePath(target));
    if (normCand == normTarget)
    {
        return true;
    }
    if (normCand == "/")
    {
        return true;
    }
    string prefix = normCand.endsWithSlash() ? normCand : normCand ~ "/";
    return normTarget.startsWith(prefix);
}

private bool endsWithSlash(string p)
{
    return p.length != 0 && (p[$ - 1] == '/' || p[$ - 1] == '\\');
}

/// Verifies a directory targeted by `bluelavacli clean` is a generated artifact directory and
/// never the project root, editable source content, a parent directory, saved games, or user config.
bool isSafeCleanTarget(string targetDir, string projectRoot, string sourceRoot, out string reason)
{
    if (targetDir.length == 0)
    {
        reason = "clean target directory is empty";
        return false;
    }
    string normTarget = buildNormalizedPath(absolutePath(targetDir));
    string normProject = buildNormalizedPath(absolutePath(projectRoot));
    string normSource = buildNormalizedPath(absolutePath(sourceRoot));

    if (normTarget == "/" || normTarget.length <= 1)
    {
        reason = "refusing to remove filesystem root";
        return false;
    }
    if (isPathSameOrAncestor(normTarget, normProject))
    {
        reason = "refusing to remove project root or an ancestor directory: '" ~ normTarget ~ "'";
        return false;
    }
    if (isPathSameOrAncestor(normTarget, normSource) || isPathSameOrAncestor(normSource, normTarget))
    {
        reason = "refusing to remove editable source directory: '" ~ normTarget ~ "'";
        return false;
    }

    string leaf = baseName(normTarget).toLower();
    foreach (protectedName; ["project", "src", "source", "save", "saves", "saved", "saved-games",
        "user-config", "preferences", ".git"])
    {
        if (leaf == protectedName)
        {
            reason = "refusing to remove protected non-artifact directory '" ~ normTarget ~ "'";
            return false;
        }
    }

    reason = null;
    return true;
}

private int runVersion()
{
    string ver = engineVersionString();
    writeln("bluelavacli ", ver, " (Blue Lava Engine ", ver, ")");
    writeln("License: GPL-3.0-or-later (redistributable Blue Lava runtime: MIT)");
    return 0;
}

private int runHelp(string topic)
{
    writeln(topic.length != 0 ? commandUsage(topic) : globalUsage);
    return 0;
}

private bool buildProjectScripts(string projectRoot, const ProjectConfig config,
    bool trusted, out string error)
{
    string sourceDir = buildPath(resolveProjectPath(projectRoot, config.sourceRoot), "game", "script", "src");
    string scriptPath = buildPath(sourceDir, "build.sh");
    try
    {
        if (!exists(scriptPath))
        {
            return true;
        }
        if (!trusted)
        {
            error = "script build '" ~ scriptPath ~ "' requires --dev-trust for a trusted source project.";
            return false;
        }
        if (!isFile(scriptPath))
        {
            error = "script build '" ~ scriptPath ~ "' is not a file.";
            return false;
        }
        int status = wait(spawnProcess(["bash", "--", "build.sh"], null, Config.none, sourceDir));
        if (status != 0)
        {
            error = "script build '" ~ scriptPath ~ "' failed with exit status " ~ status.to!string ~ ".";
            return false;
        }
        return true;
    }
    catch (Exception ex)
    {
        error = "unable to execute script build '" ~ scriptPath ~ "': " ~ ex.msg;
        return false;
    }
}

private int runValidate(const CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    CookOptions cookOpts = buildCookOptions(options, locator);
    auto cooker = new ContentCooker();
    CookReport report = cooker.validateProject(projectRoot, cookOpts);
    printDiagnostics(report.diagnostics);
    if (!report.ok)
    {
        stderr.writeln("bluelavacli: validation failed for '", projectRoot, "'.");
        return 1;
    }
    size_t totalFiles = 0;
    foreach (ref pkg; report.packages)
    {
        totalFiles += pkg.cookedCount;
    }
    writeln("Validated project '", projectRoot, "': ", report.packages.length,
        " package(s), ", totalFiles, " file(s) checked.");
    return 0;
}

private int runCook(const CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string err;
    if (!loadProjectConfig(projectRoot, config, err) ||
        !buildProjectScripts(projectRoot, config, options.devTrust, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    string explicitBuild = options.outputDir.length != 0 ? options.outputDir : options.buildDir;
    CookOptions cookOpts = buildCookOptions(options, locator, explicitBuild);
    auto cooker = new ContentCooker();
    CookReport report = cooker.cookProject(projectRoot, cookOpts);
    printDiagnostics(report.diagnostics);
    if (!report.ok)
    {
        stderr.writeln("bluelavacli: cooking failed for '", projectRoot, "'.");
        return 1;
    }
    foreach (ref pkg; report.packages)
    {
        if (pkg.reused)
        {
            writeln("  [reused] ", pkg.packageIdentifier, " -> ", pkg.databasePath);
        }
        else
        {
            writeln("  [cooked] ", pkg.packageIdentifier, " (cooked=", pkg.cookedCount,
                ", deleted=", pkg.deletedCount, ", unchanged=", pkg.unchangedCount,
                ") -> ", pkg.databasePath);
        }
    }
    writeln("Cooked ", report.packages.length, " package(s) into ", report.buildRoot);
    return 0;
}

private int runDevelopment(const CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string err;
    if (!loadProjectConfig(projectRoot, config, err) ||
        !buildProjectScripts(projectRoot, config, options.devTrust, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    bool useHeadless = options.headless || config.devHeadless;

    // When forcing a full recook or using expansion/mod DB name overrides, run ContentCooker
    // explicitly before handing off to the development Player (which reuses unchanged DBs and
    // attaches DevelopmentLiveUpdater for live session updates).
    if (options.force || options.expansionDatabaseNames.length != 0 || options.modDatabaseNames.length != 0)
    {
        CookOptions cookOpts = buildCookOptions(options, locator);
        auto cooker = new ContentCooker();
        CookReport cookRep = cooker.cookProject(projectRoot, cookOpts);
        printDiagnostics(cookRep.diagnostics);
        if (!cookRep.ok)
        {
            stderr.writeln("bluelavacli: cooking failed for '", projectRoot, "'.");
            return 1;
        }
    }

    string devPlayerExe;
    if (!locator.findPlayerExecutable(true, useHeadless, options.playerBinaryOverride, devPlayerExe, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    string[] scriptLanguages;
    string[] unselectedScripts;
    if (!options.playerArgs.canFind("--no-scripts") &&
        !ContentCooker.resolveScriptLanguages(projectRoot, config, scriptLanguages, unselectedScripts, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    foreach (script; unselectedScripts)
    {
        stderr.writeln("bluelavacli: warning: ", script);
    }
    if (!options.playerArgs.canFind("--no-scripts"))
    {
        foreach (problem; ContentCooker.scriptApiProblems(projectRoot, config))
        {
            stderr.writeln("bluelavacli: warning: ", problem);
        }
    }
    string[] languageRoots;
    version (linux)
    {
        foreach (language; scriptLanguages)
        {
            ScriptCompanions companions;
            if (!locator.findScriptCompanions(language, options.scriptSdks, companions, err))
            {
                stderr.writeln("bluelavacli: warning: ", err);
            }
            else if (!languageRoots.canFind(companions.root))
            {
                languageRoots ~= companions.root;
            }
        }
    }

    string[] cmd = [devPlayerExe, "--project", projectRoot];
    if (useHeadless)
    {
        cmd ~= "--headless";
    }
    if (options.buildDir.length != 0)
    {
        cmd ~= ["--build-dir", buildNormalizedPath(absolutePath(options.buildDir))];
    }
    if (options.gameDatabaseName.length != 0)
    {
        cmd ~= ["--game-db-name", options.gameDatabaseName];
    }

    if (options.resourcesDir.length != 0)
    {
        cmd ~= ["--resources", buildNormalizedPath(absolutePath(options.resourcesDir))];
    }
    else if (!useHeadless)
    {
        string foundRes;
        string resErr;
        if (locator.findBuiltinResourcesDir(null, foundRes, resErr))
        {
            cmd ~= ["--resources", foundRes];
        }
    }

    bool hasExplicitCapabilities = options.playerArgs.canFind("--capability");
    if (!hasExplicitCapabilities)
    {
        foreach (cap; config.devCapabilities)
        {
            cmd ~= ["--capability", cap];
        }
    }
    cmd ~= options.playerArgs;

    try
    {
        string[string] childEnvironment;
        string backendDirectory = useHeadless ? null : locator.findAudioBackendDirectory();
        if (backendDirectory.length != 0)
        {
            string inherited = environment.get("LD_LIBRARY_PATH", "");
            childEnvironment["LD_LIBRARY_PATH"] = inherited.length == 0 ? backendDirectory :
                inherited ~ ":" ~ backendDirectory;
        }
        string[] workerPath;
        foreach (root; languageRoots)
        {
            workerPath ~= buildPath(root, "libexec");
        }
        if (workerPath.length != 0)
        {
            childEnvironment[scriptWorkerPathEnvironment] = workerPath.join(":");
        }
        auto pid = spawnProcess(cmd, childEnvironment);
        return wait(pid);
    }
    catch (Exception ex)
    {
        stderr.writeln("bluelavacli: failed to launch development Player '", devPlayerExe, "': ", ex.msg);
        return 1;
    }
}

/// Finds the script languages to bundle. False, after printing why, when a script uses one the project does not allow.
private bool resolveSelectedLanguages(string projectRoot, const ProjectConfig config, out string[] languages)
{
    string[] unselected;
    string err;
    if (!ContentCooker.resolveScriptLanguages(projectRoot, config, languages, unselected, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return false;
    }
    foreach (script; unselected)
    {
        stderr.writeln("bluelavacli: error: ", script);
    }
    return unselected.length == 0;
}

private int runBuild(const CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string err;
    if (!loadProjectConfig(projectRoot, config, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    string prodPlayerExe;
    if (!locator.findPlayerExecutable(false, options.headless, options.playerBinaryOverride, prodPlayerExe, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    if (options.playerBinaryOverride.length == 0 && baseName(prodPlayerExe).indexOf("-dev") >= 0)
    {
        stderr.writeln("bluelavacli: refusing to package development Player executable '",
            prodPlayerExe, "' into a production bundle.");
        return 1;
    }

    // Report a refused language before the script build, which can also need permission. The build can add scripts,
    // so the languages are resolved again after it.
    string[] authoredLanguages;
    if (!resolveSelectedLanguages(projectRoot, config, authoredLanguages))
    {
        return 1;
    }
    if (!buildProjectScripts(projectRoot, config, options.devTrust, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    CookOptions cookOpts = buildCookOptions(options, locator);
    auto cooker = new ContentCooker();
    CookReport cookRep = cooker.cookProject(projectRoot, cookOpts);
    printDiagnostics(cookRep.diagnostics);
    if (!cookRep.ok)
    {
        stderr.writeln("bluelavacli: build failed during cooking for '", projectRoot, "'.");
        return 1;
    }

    string gameId = config.projectIdentifier;
    string gameTitle = config.displayName;
    string gameIcon;
    string gameLicense = "Unspecified";
    string sourceRoot = resolveProjectPath(projectRoot, config.sourceRoot);
    string gameManPath = findPackageManifestFile(buildPath(sourceRoot, "game"));
    if (gameManPath !is null && exists(gameManPath) && isFile(gameManPath))
    {
        GameManifest man;
        string manErr;
        if (parseManifestJson(readText(gameManPath), man, manErr))
        {
            if (man.identifier.length != 0) gameId = man.identifier;
            if (man.license.length != 0) gameLicense = man.license;
            if (man.title.length != 0)
            {
                gameTitle = man.title;
            }
            gameIcon = man.icon;
        }
    }

    string builtinResDir;
    string resErr;
    bool hasBuiltinRes = false;
    if (!options.headless || options.resourcesDir.length != 0)
    {
        hasBuiltinRes = locator.findBuiltinResourcesDir(options.resourcesDir, builtinResDir, resErr);
        if (resErr.length != 0)
        {
            stderr.writeln("bluelavacli: ", resErr);
            return 1;
        }
        if (!hasBuiltinRes && !options.headless)
        {
            stderr.writeln("bluelavacli: unable to locate Blue Lava built-in resources for windowed bundle. ",
                "Pass --resources PATH or use --headless.");
            return 1;
        }
    }

    string[] scriptLanguages;
    if (!resolveSelectedLanguages(projectRoot, config, scriptLanguages))
    {
        return 1;
    }
    foreach (problem; ContentCooker.scriptApiProblems(projectRoot, config))
    {
        stderr.writeln("bluelavacli: warning: ", problem);
    }
    foreach (language; options.scriptRuntimes.keys)
    {
        if (!scriptLanguages.canFind(language))
        {
            stderr.writeln("bluelavacli: --script-runtime ", language, " was given, but the project does not use ",
                language, ".");
            return 1;
        }
    }

    BundleAssetEntry[] runtimeLibs;
    BundleAssetEntry[] workers;
    BundleAssetEntry[] licenseFiles;
    string notices;
    if (!locator.collectRuntimeBundleAssets(prodPlayerExe, projectRoot, hasBuiltinRes ? builtinResDir : null,
        gameId, gameLicense, scriptLanguages, options.scriptSdks,
        runtimeLibs, workers, licenseFiles, notices, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    BundleAssetEntry[] scriptRuntimeFiles;
    foreach (language, home; options.scriptRuntimes)
    {
        if (!collectScriptRuntime(language, home, workers, scriptRuntimeFiles, notices, err))
        {
            stderr.writeln("bluelavacli: ", err);
            return 1;
        }
    }

    string bundleOutputDir = options.outputDir.length != 0
        ? buildNormalizedPath(absolutePath(options.outputDir))
        : resolveProjectPath(projectRoot, config.bundleRoot);
    string exeName = options.executableName.length != 0
        ? options.executableName
        : (config.executableName.length != 0 ? config.executableName : gameId);

    BundleAssemblyOptions bundleOpts;
    bundleOpts.bundleOutputDir = bundleOutputDir;
    bundleOpts.playerExecutablePath = prodPlayerExe;
    bundleOpts.gameIdentifier = gameId;
    bundleOpts.gameTitle = gameTitle.length != 0 ? gameTitle : gameId;
    bundleOpts.gameIcon = gameIcon;
    bundleOpts.headless = options.headless;
    if (options.includeReadme.get(config.includeReadme))
    {
        string readme = buildPath(projectRoot, "README.md");
        if (exists(readme) && isFile(readme) && !isSymlink(readme))
        {
            bundleOpts.readmePath = readme;
        }
    }
    bundleOpts.executableName = exeName;
    bundleOpts.builtinResourcesDir = hasBuiltinRes ? builtinResDir : null;
    bundleOpts.runtimeLibraries = runtimeLibs;
    bundleOpts.workerExecutables = workers ~ scriptRuntimeFiles;
    bundleOpts.licenseFiles = licenseFiles;
    bundleOpts.generatedNoticeText = notices;

    if (!ContentCooker.assembleBundle(cookRep, bundleOpts, err))
    {
        stderr.writeln("bluelavacli: bundle assembly failed: ", err);
        return 1;
    }

    writeln("Built redistributable bundle at ", bundleOutputDir);
    version (Windows)
    {
        if (!exeName.toLower.endsWith(".exe"))
        {
            exeName ~= ".exe";
        }
    }
    writeln("  Executable: ", buildPath(bundleOutputDir, exeName),
        options.headless ? " (headless)" : " (windowed)");
    writeln("  Packages:   ", cookRep.packages.length);
    writeln("  Libraries:  ", runtimeLibs.length, " shared library file(s), ",
        workers.length, " sandbox worker(s)");
    if (scriptLanguages.length != 0)
    {
        writeln("  Languages:  ", scriptLanguages.join(", "));
    }
    foreach (language; scriptLanguages)
    {
        if (language == "java" || language == "python")
        {
            writeln("  Runtime:    ", language, (language in options.scriptRuntimes) !is null
                ? " runtime included"
                : " runtime not included. Players need " ~ scriptRuntimeRequirement(language, workers) ~
                    ", or rebuild with --script-runtime " ~ language ~ "=PATH.");
        }
    }
    writeln("  Licenses:   ", licenseFiles.length + 1, " notice file(s)");
    return 0;
}

/// Builds the bundle unless told not to, then packages it. Problems with the choices are reported before the build.
private int runPackage(const CliOptions options, const CliRuntimeLocator locator)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    PackageProject project;
    string err;
    if (!loadPackageProject(projectRoot, project, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }
    if (options.outputDir.length != 0)
    {
        project.bundleDirectory = buildNormalizedPath(absolutePath(options.outputDir));
    }
    PackageFormat[] formats;
    foreach (name; options.packageFormats.length != 0 ? options.packageFormats : project.settings.formats)
    {
        PackageFormatInfo info;
        if (!findPackageFormat(name, info))
        {
            stderr.writeln("bluelavacli: unknown package format '", name, "'. Run 'bluelavacli help package'.");
            return 1;
        }
        if (!formats.canFind(info.format))
        {
            formats ~= info.format;
        }
    }
    if (formats.length == 0)
    {
        stderr.writeln("bluelavacli: choose a package format with --format, or in Designer's Package dialog.");
        return 1;
    }
    bool ready = true;
    foreach (format; formats)
    {
        string problem = packageFormatUnavailable(format, options.toolPaths);
        if (problem.length == 0)
        {
            problem = packageProblem(format, project);
        }
        if (problem.length != 0)
        {
            stderr.writeln("bluelavacli: ", packageFormatInfo(format).label, ": ", problem);
            ready = false;
        }
    }
    if (!ready)
    {
        return 1;
    }
    if (!options.packageWithoutBuild)
    {
        int status = runBuild(options, locator);
        if (status != 0)
        {
            return status;
        }
    }
    string saved = project.settings.outputDirectory;
    string outputDir = options.packageOutputDir.length != 0
        ? buildNormalizedPath(absolutePath(options.packageOutputDir))
        : resolveProjectPath(projectRoot, saved.length != 0 ? saved : defaultPackageDirectory);
    if (!createPackages(project, formats, outputDir, options.toolPaths, err))
    {
        stderr.writeln("bluelavacli: packaging failed: ", err);
        return 1;
    }
    return 0;
}

private int runClean(const CliOptions options)
{
    string projectRoot = buildNormalizedPath(absolutePath(options.projectPath));
    ProjectConfig config;
    string err;
    if (!loadProjectConfig(projectRoot, config, err))
    {
        stderr.writeln("bluelavacli: ", err);
        return 1;
    }

    string sourceRoot = resolveProjectPath(projectRoot, config.sourceRoot);
    string[] targets;
    if (!options.cleanBundleOnly)
    {
        string buildTarget = options.buildDir.length != 0
            ? buildNormalizedPath(absolutePath(options.buildDir))
            : resolveProjectPath(projectRoot, config.buildRoot);
        targets ~= buildTarget;
    }
    if (!options.cleanBuildOnly)
    {
        string bundleTarget = options.outputDir.length != 0
            ? buildNormalizedPath(absolutePath(options.outputDir))
            : resolveProjectPath(projectRoot, config.bundleRoot);
        if (!targets.canFind(bundleTarget))
        {
            targets ~= bundleTarget;
        }
    }

    // Validate all targets before removing anything.
    foreach (target; targets)
    {
        string safetyErr;
        if (!isSafeCleanTarget(target, projectRoot, sourceRoot, safetyErr))
        {
            stderr.writeln("bluelavacli: ", safetyErr);
            return 1;
        }
    }

    size_t removedCount = 0;
    foreach (target; targets)
    {
        if (!exists(target))
        {
            continue;
        }
        if (!isDir(target))
        {
            stderr.writeln("bluelavacli: refusing to remove non-directory path '", target, "'.");
            return 1;
        }
        try
        {
            removeGeneratedDirectory(target);
            writeln("Removed ", target);
            ++removedCount;
        }
        catch (Exception ex)
        {
            stderr.writeln("bluelavacli: failed to remove '", target, "': ", ex.msg);
            return 1;
        }
    }

    if (removedCount == 0)
    {
        writeln("Nothing to clean for '", projectRoot, "'.");
    }
    return 0;
}

int runCli(const CliOptions options)
{
    if (options.showHelp || options.command == CliCommand.help)
    {
        return runHelp(options.helpTopic);
    }

    CliRuntimeLocator locator = CliRuntimeLocator.fromProcess();
    final switch (options.command)
    {
        case CliCommand.help:
            return runHelp(options.helpTopic);
        case CliCommand.version_:
            return runVersion();
        case CliCommand.validate:
            return runValidate(options, locator);
        case CliCommand.cook:
            return runCook(options, locator);
        case CliCommand.run:
            return runDevelopment(options, locator);
        case CliCommand.build:
            return runBuild(options, locator);
        case CliCommand.package_:
            return runPackage(options, locator);
        case CliCommand.clean:
            return runClean(options);
    }
}
