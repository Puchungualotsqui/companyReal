package main

import rl "vendor:raylib"
import "core:math"

UI_SOUND_RATE :: 22050

@(private = "file")
uiAudio: struct {
	ready:   bool,
	click:   rl.Sound,
	hover:   rl.Sound,
	options: Options,
}

AudioMakeTone :: proc(fromHz, toHz, seconds, amplitude: f32) -> rl.Sound {
	frames := max(1, int(f32(UI_SOUND_RATE)*seconds))
	samples := make([]i16, frames)
	defer delete(samples)
	phase: f32
	for frame in 0..<frames {
		progress := f32(frame)/f32(frames)
		frequency := fromHz+(toHz-fromHz)*progress
		phase += frequency/UI_SOUND_RATE
		envelope := (1-progress)*(1-progress)
		value := math.sin(phase*2*math.PI)*envelope*amplitude
		samples[frame] = i16(clamp(value, -1, 1)*32767)
	}
	wave := rl.Wave {
		frameCount = u32(frames),
		sampleRate = UI_SOUND_RATE,
		sampleSize = 16,
		channels   = 1,
		data       = raw_data(samples),
	}
	return rl.LoadSoundFromWave(wave)
}

AudioInit :: proc(options: Options) {
	uiAudio = {}
	uiAudio.options = options
	rl.InitAudioDevice()
	if !rl.IsAudioDeviceReady() do return
	uiAudio.click = AudioMakeTone(520, 220, 0.09, 0.35)
	uiAudio.hover = AudioMakeTone(880, 660, 0.035, 0.12)
	uiAudio.ready = true
	rl.SetMasterVolume(options.masterVolume)
}

AudioDeinit :: proc() {
	if !uiAudio.ready do return
	rl.UnloadSound(uiAudio.click)
	rl.UnloadSound(uiAudio.hover)
	rl.CloseAudioDevice()
	uiAudio = {}
}

AudioApplyOptions :: proc(options: Options) {
	uiAudio.options = options
	if uiAudio.ready do rl.SetMasterVolume(options.masterVolume)
}

AudioPlayClick :: proc() {
	if !uiAudio.ready || !uiAudio.options.uiSounds do return
	rl.PlaySound(uiAudio.click)
}

AudioPlayHover :: proc() {
	if !uiAudio.ready || !uiAudio.options.uiSounds do return
	rl.PlaySound(uiAudio.hover)
}
