// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// The effects of a saved mix, applied in place to interleaved stereo.
module bluelava.modules.audio.effects;

import bluelava.modules.audio.api : AudioEffect;
import bluelava.sulfur.native;
import std.math : PI, SQRT1_2, cos, exp, fabs, log10, pow, sin, sqrt;

/// The effects of one group in order. Changing a setting keeps an effect's tail and envelope.
final class EffectChain
{
    private AudioEffect[] effects;
    private Processor[] processors;
    private immutable uint sampleRate;

    this(uint sampleRate) { this.sampleRate = sampleRate; }

    sulfur_status set(const AudioEffect[] next)
    {
        bool same = next.length == effects.length;
        foreach (i; 0 .. same ? next.length : 0)
            same = same && next[i].type == effects[i].type;
        if (!same)
        {
            destroy();
            foreach (ref effect; next)
                processors ~= makeProcessor(effect);
        }
        effects = null;
        foreach (ref effect; next)
            effects ~= effect.dup;
        foreach (i, ref effect; next)
        {
            if (processors[i] is null)
                continue;
            auto status = processors[i].configure(effect, sampleRate);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status process(float[] stereo)
    {
        foreach (i, processor; processors)
        {
            // An effect that this version cannot play passes the sound on.
            if (processor is null || !effects[i].enabled)
                continue;
            auto status = processor.process(stereo);
            if (status != SULFUR_STATUS_SUCCESS)
                return status;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    void destroy()
    {
        foreach (processor; processors)
            if (processor !is null)
                processor.release();
        processors = null;
        effects = null;
    }
}

private interface Processor
{
    sulfur_status configure(const AudioEffect effect, uint sampleRate);
    sulfur_status process(float[] stereo);
    void release();
}

private Processor makeProcessor(const AudioEffect effect)
{
    switch (effect.unsupported.length ? null : effect.type)
    {
        case "eq": return new Equalizer;
        case "compressor": return new Compressor;
        case "reverb": return new Reverb;
        case "limiter": return new Limiter;
        default: return null;
    }
}

private double ratio(double decibels) { return pow(10.0, decibels / 20); }

/// A low shelf at 200 Hz, a bell at 1 kHz and a high shelf at 4 kHz.
private final class Equalizer : Processor
{
    private static struct Band
    {
        double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
        double[2] first = 0, second = 0;

        float next(float input, size_t channel)
        {
            double output = b0 * input + first[channel];
            first[channel] = b1 * input - a1 * output + second[channel];
            second[channel] = b2 * input - a2 * output;
            return cast(float) output;
        }

        void set(double c0, double c1, double c2, double d0, double d1, double d2)
        {
            b0 = c0 / d0;
            b1 = c1 / d0;
            b2 = c2 / d0;
            a1 = d1 / d0;
            a2 = d2 / d0;
        }
    }
    private Band[3] bands;

    // The formulas are from the Audio EQ Cookbook by Robert Bristow-Johnson.
    sulfur_status configure(const AudioEffect effect, uint sampleRate)
    {
        void shelf(ref Band band, double frequency, double decibels, double side)
        {
            double a = pow(10.0, decibels / 40), w = 2 * PI * frequency / sampleRate;
            double c = side * cos(w), slope = 2 * sqrt(a) * sin(w) * SQRT1_2;
            band.set(a * (a + 1 - (a - 1) * c + slope), side * 2 * a * (a - 1 - (a + 1) * c),
                a * (a + 1 - (a - 1) * c - slope), a + 1 + (a - 1) * c + slope,
                side * -2 * (a - 1 + (a + 1) * c), a + 1 + (a - 1) * c - slope);
        }
        shelf(bands[0], 200, effect.setting("low"), 1);
        double a = pow(10.0, effect.setting("mid") / 40), w = 2 * PI * 1000 / sampleRate;
        double alpha = sin(w) * SQRT1_2;
        bands[1].set(1 + alpha * a, -2 * cos(w), 1 - alpha * a, 1 + alpha / a, -2 * cos(w), 1 - alpha / a);
        shelf(bands[2], 4000, effect.setting("high"), -1);
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status process(float[] stereo)
    {
        foreach (i, ref sample; stereo)
            foreach (ref band; bands)
                sample = band.next(sample, i % 2);
        return SULFUR_STATUS_SUCCESS;
    }

    void release() {}
}

/// Turns both channels down together while the louder one is over the threshold.
private final class Compressor : Processor
{
    private double threshold, slope, makeup, attack, release_;
    /// How far the sound is turned down now, in decibels.
    private double reduction = 0;

    sulfur_status configure(const AudioEffect effect, uint sampleRate)
    {
        double step(string key) { return 1 - exp(-1000.0 / (effect.setting(key) * sampleRate)); }
        threshold = effect.setting("threshold");
        slope = 1 - 1.0 / effect.setting("ratio");
        makeup = effect.setting("makeup");
        attack = step("attack");
        release_ = step("release");
        return SULFUR_STATUS_SUCCESS;
    }

    sulfur_status process(float[] stereo)
    {
        for (size_t i = 0; i + 1 < stereo.length; i += 2)
        {
            double left = fabs(stereo[i]), right = fabs(stereo[i + 1]);
            double peak = left > right ? left : right;
            double over = peak > 1e-6 ? 20 * log10(peak) - threshold : 0;
            double target = over > 0 ? over * slope : 0;
            reduction += (target - reduction) * (target > reduction ? attack : release_);
            float gain = cast(float) ratio(makeup - reduction);
            stereo[i] *= gain;
            stereo[i + 1] *= gain;
        }
        return SULFUR_STATUS_SUCCESS;
    }

    void release() {}
}

/// Sulfur's reverb and limiter take one buffer for each channel.
private abstract class PlanarProcessor : Processor
{
    private float[] left, right;
    private uint sampleRate;

    sulfur_status configure(const AudioEffect effect, uint sampleRate)
    {
        this.sampleRate = sampleRate;
        return update(effect);
    }

    sulfur_status process(float[] stereo)
    {
        size_t frames = stereo.length / 2;
        if (!frames)
            return SULFUR_STATUS_SUCCESS;
        if (left.length < frames)
            left.length = right.length = frames;
        foreach (i; 0 .. frames)
        {
            left[i] = stereo[2 * i];
            right[i] = stereo[2 * i + 1];
        }
        sulfur_audio_layout layout;
        sulfur_audio_buffer_view view;
        auto status = sulfur_audio_layout_get_standard(SULFUR_AUDIO_LAYOUT_STEREO, &layout);
        if (status == SULFUR_STATUS_SUCCESS)
            status = sulfur_audio_layout_fill_format(&layout, &view.format);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        view.format.sample_type = SULFUR_AUDIO_SAMPLE_F32;
        view.format.layout = SULFUR_AUDIO_PLANAR;
        view.format.sample_rate = sampleRate;
        view.frames = frames;
        view.planes[0] = left.ptr;
        view.planes[1] = right.ptr;
        status = run(view);
        foreach (i; 0 .. frames)
        {
            stereo[2 * i] = left[i];
            stereo[2 * i + 1] = right[i];
        }
        return status;
    }

    protected abstract sulfur_status update(const AudioEffect effect);
    protected abstract sulfur_status run(ref sulfur_audio_buffer_view view);
}

private final class Reverb : PlanarProcessor
{
    private sulfur_audio_reverb* native;

    protected override sulfur_status update(const AudioEffect effect)
    {
        auto description = sulfur_audio_reverb_description_default();
        description.decay_seconds[] = effect.setting("decay");
        description.pre_delay_seconds = effect.setting("delay") / 1000;
        description.wet = effect.setting("mix") / 100;
        description.dry = 1 - description.wet;
        return native is null ? sulfur_audio_reverb_create(&description, 2, sampleRate, &native) :
            sulfur_audio_reverb_set_description(native, &description);
    }

    protected override sulfur_status run(ref sulfur_audio_buffer_view view)
    {
        return sulfur_audio_reverb_process(native, &view);
    }

    void release()
    {
        sulfur_audio_reverb_destroy(native);
        native = null;
    }
}

private final class Limiter : PlanarProcessor
{
    private sulfur_audio_limiter* native;
    private sulfur_audio_limiter_description current;

    protected override sulfur_status update(const AudioEffect effect)
    {
        auto description = sulfur_audio_limiter_description_default();
        description.threshold_dbtp = effect.setting("ceiling");
        description.release_seconds = effect.setting("release") / 1000;
        if (native !is null && description == current)
            return SULFUR_STATUS_SUCCESS;
        // A limiter's settings are fixed when it is made.
        sulfur_audio_limiter* next;
        auto status = sulfur_audio_limiter_create(&description, 2, sampleRate, &next);
        if (status != SULFUR_STATUS_SUCCESS)
            return status;
        sulfur_audio_limiter_destroy(native);
        native = next;
        current = description;
        return status;
    }

    protected override sulfur_status run(ref sulfur_audio_buffer_view view)
    {
        return sulfur_audio_limiter_process(native, &view);
    }

    void release()
    {
        sulfur_audio_limiter_destroy(native);
        native = null;
    }
}
