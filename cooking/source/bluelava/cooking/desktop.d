// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.cooking.desktop;

import bluelava.sulfur.native : sulfur_image, sulfur_image_information, sulfur_image_decode_memory,
    sulfur_image_destroy, sulfur_image_get_information, sulfur_image_get_pixels, SULFUR_STATUS_SUCCESS;
import std.bitmanip : nativeToBigEndian, nativeToLittleEndian;
import std.digest.crc : crc32Of;
import std.exception : enforce;
import std.file : mkdirRecurse, read, write;
import std.path : buildPath;
import std.zlib : compress;

/// Bazel marks Windows build outputs read-only, and a file copy keeps that attribute.
/// Clear it before rewriting an executable or deleting a generated tree.
void clearWindowsReadOnly(string path)
{
    version (Windows)
    {
        import core.sys.windows.windows : FILE_ATTRIBUTE_READONLY;
        import std.file : exists, getAttributes, setAttributes;

        if (path.length == 0 || !exists(path))
        {
            return;
        }
        uint attributes = getAttributes(path);
        if ((attributes & FILE_ATTRIBUTE_READONLY) != 0)
        {
            setAttributes(path, attributes & ~FILE_ATTRIBUTE_READONLY);
        }
    }
}

private void pngChunk(ref ubyte[] png, string kind, const(ubyte)[] data)
{
    png ~= nativeToBigEndian(cast(uint) data.length);
    size_t start = png.length;
    png ~= cast(const(ubyte)[]) kind;
    png ~= data;
    auto checksum = crc32Of(png[start .. $]);
    png ~= checksum[3];
    png ~= checksum[2];
    png ~= checksum[1];
    png ~= checksum[0];
}

private ubyte[] iconPng(const(ubyte)[] pixels, const sulfur_image_information info, uint size)
{
    import std.algorithm.comparison : max;

    ubyte[] rows = new ubyte[size * (1 + 4 * size)];
    uint dimension = max(info.width, info.height);
    uint width = max(1u, info.width * size / dimension);
    uint height = max(1u, info.height * size / dimension);
    foreach (uint y; 0 .. height)
    {
        uint top = y * info.height / height;
        uint bottom = max(top + 1, (y + 1) * info.height / height);
        foreach (uint x; 0 .. width)
        {
            uint left = x * info.width / width;
            uint right = max(left + 1, (x + 1) * info.width / width);
            ulong[3] color;
            ulong alpha;
            foreach (row; top .. bottom)
            {
                foreach (col; left .. right)
                {
                    size_t src = row * info.stride + 4 * col;
                    uint opacity = pixels[src + 3];
                    alpha += opacity;
                    foreach (channel; 0 .. 3)
                    {
                        color[channel] += pixels[src + channel] * opacity;
                    }
                }
            }
            if (alpha != 0)
            {
                size_t dst = (y + (size - height) / 2) * (1 + 4 * size) + 1 + 4 * (x + (size - width) / 2);
                foreach (channel; 0 .. 3)
                {
                    rows[dst + channel] = cast(ubyte) (color[channel] / alpha);
                }
                rows[dst + 3] = cast(ubyte) (alpha / ((right - left) * (bottom - top)));
            }
        }
    }

    return pngFile(size, size, rows);
}

/// The PNG file holding `rows` of straight-alpha RGBA pixels, each row after its filter byte.
ubyte[] pngFile(uint width, uint height, const(ubyte)[] rows)
{
    ubyte[] png = [137, 80, 78, 71, 13, 10, 26, 10];
    ubyte[] header = nativeToBigEndian(width).dup;
    header ~= nativeToBigEndian(height);
    ubyte[5] format = [8, 6, 0, 0, 0];
    header ~= format[];
    pngChunk(png, "IHDR", header);
    pngChunk(png, "IDAT", cast(ubyte[]) compress(rows));
    pngChunk(png, "IEND", null);
    return png;
}

enum uint[] iconSizes = [16, 24, 32, 48, 64, 128, 256];

ubyte[][] desktopIcons(const(ubyte)[] source, bool multiple)
{
    return squareIcons(source, multiple ? iconSizes : [256u]);
}

/// One square PNG for each size, with the image centered on transparency. Null when Sulfur cannot
/// decode `source`.
ubyte[][] squareIcons(const(ubyte)[] source, const uint[] sizes)
{
    sulfur_image* image;
    if (source.length == 0 ||
        sulfur_image_decode_memory(source.ptr, source.length, 4096, 16_777_216, &image) != SULFUR_STATUS_SUCCESS)
    {
        return null;
    }
    scope (exit) sulfur_image_destroy(image);
    sulfur_image_information info;
    const(ubyte)* pixels;
    if (sulfur_image_get_information(image, &info) != SULFUR_STATUS_SUCCESS ||
        sulfur_image_get_pixels(image, &pixels) != SULFUR_STATUS_SUCCESS)
    {
        return null;
    }
    ubyte[][] icons;
    foreach (size; sizes)
    {
        icons ~= iconPng(pixels[0 .. info.byte_count], info, size);
    }
    return icons;
}

version (Windows)
{
    void embedIcons(string executable, ubyte[][] icons)
    {
        import core.sys.windows.windows : BeginUpdateResourceW, EndUpdateResourceW, MAKEINTRESOURCEW,
            UpdateResourceW;
        import std.utf : toUTF16z;
        import std.windows.syserror : wenforce;

        enforce(icons.length == iconSizes.length, "Incomplete executable icon");
        clearWindowsReadOnly(executable);
        auto update = wenforce(BeginUpdateResourceW(executable.toUTF16z, false), "Open executable for icons");
        scope (failure)
        {
            if (update !is null)
            {
                wenforce(EndUpdateResourceW(update, true), "Discard icon update");
            }
        }
        ubyte[] group = [0, 0, 1, 0, cast(ubyte) icons.length, 0];
        foreach (i, icon; icons)
        {
            ushort id = cast(ushort) (i + 1);
            ubyte size = cast(ubyte) iconSizes[i];
            ubyte[8] entry = [size, size, 0, 0, 1, 0, 32, 0];
            group ~= entry[];
            group ~= nativeToLittleEndian(cast(uint) icon.length);
            group ~= nativeToLittleEndian(id);
            wenforce(UpdateResourceW(update, MAKEINTRESOURCEW(3), MAKEINTRESOURCEW(id), 0,
                icon.ptr, cast(uint) icon.length), "Embed application icon");
        }
        wenforce(UpdateResourceW(update, MAKEINTRESOURCEW(14), MAKEINTRESOURCEW(1), 0,
            group.ptr, cast(uint) group.length), "Embed icon group");
        auto handle = update;
        update = null;
        wenforce(EndUpdateResourceW(handle, false), "Save executable icons");
    }

    version (BlueLavaReleaseIcons)
    {
        int main(string[] args)
        {
            enforce(args.length >= 3, "Expected a PNG and one or more executable paths");
            auto icons = desktopIcons(cast(ubyte[]) read(args[1]), true);
            foreach (path; args[2 .. $])
            {
                embedIcons(path, icons);
            }
            return 0;
        }
    }
}
else
{
    void stageDesktopEntry(string bundle, string applicationId, string title, string executable, ubyte[] icon)
    {
        import std.string : indexOf, replace;
        enforce(executable.indexOf('\n') < 0 && executable.indexOf('\r') < 0,
            "Line breaks are not allowed in desktop executable names");
        string apps = buildPath(bundle, "share", "applications");
        string images = buildPath(bundle, "share", "icons", "hicolor", "256x256", "apps");
        mkdirRecurse(apps);
        if (icon.length != 0)
        {
            mkdirRecurse(images);
            write(buildPath(images, applicationId ~ ".png"), icon);
        }
        string name = title.replace("\\", "\\\\").replace("\n", " ").replace("\r", " ");
        string command = executable.replace("\\", "\\\\\\\\").replace("\"", "\\\\\"")
            .replace("$", "\\\\$").replace("\x60", "\\\\\x60").replace("%", "%%");
        write(buildPath(apps, applicationId ~ ".desktop"),
            "[Desktop Entry]\nType=Application\nName=" ~ name ~ "\nExec=\"" ~ command ~
            "\"\nIcon=" ~ (icon.length != 0 ? applicationId : "applications-games") ~
            "\nTerminal=false\nCategories=Game;\n");
    }
}
