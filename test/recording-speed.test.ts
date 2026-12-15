import { mkdtempSync, rmSync, statSync, writeFileSync } from "node:fs";
import { execFileSync, spawnSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test, expect } from "@playwright/test";
import { changeRecordingSpeed } from "../src/recording-speed";

const ffmpegInstalled = spawnSync("ffmpeg", ["-version"], { stdio: "ignore" }).status === 0;

const durationOf = (videoPath: string): number =>
	Number(execFileSync("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", videoPath]).toString());

const frameCountOf = (videoPath: string): number =>
	Number(execFileSync("ffprobe", ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=nb_frames", "-of", "csv=p=0", videoPath]).toString());

test.describe("changeRecordingSpeed", () => {
	let dir: string;
	let videoPath: string;

	test.beforeEach(() => {
		dir = mkdtempSync(join(tmpdir(), "recording-speed-"));
		videoPath = join(dir, "recording.mp4");
	});

	test.afterEach(() => {
		rmSync(dir, { recursive: true, force: true });
	});

	const recordSixSeconds = () => {
		execFileSync("ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "testsrc=duration=6:size=160x120:rate=30", "-c:v", "libx264", "-pix_fmt", "yuv420p", videoPath]);
	};

	test("should leave the video untouched at speed 1", async () => {
		writeFileSync(videoPath, "not a video");

		expect(await changeRecordingSpeed(videoPath, 1)).toBeUndefined();
		expect(statSync(videoPath).size).toBe("not a video".length);
	});

	test("should make the video shorter and keep every frame when sped up", async () => {
		test.skip(!ffmpegInstalled, "needs ffmpeg");
		recordSixSeconds();

		expect(await changeRecordingSpeed(videoPath, 1.5)).toBeUndefined();

		expect(durationOf(videoPath)).toBeCloseTo(4, 0);
		expect(frameCountOf(videoPath)).toBe(180);
	});

	test("should make the video longer when slowed down", async () => {
		test.skip(!ffmpegInstalled, "needs ffmpeg");
		recordSixSeconds();

		expect(await changeRecordingSpeed(videoPath, 0.5)).toBeUndefined();

		expect(durationOf(videoPath)).toBeCloseTo(12, 0);
	});

	test("should keep the original file and explain why when ffmpeg cannot read it", async () => {
		test.skip(!ffmpegInstalled, "needs ffmpeg");
		writeFileSync(videoPath, "not a video");

		const error = await changeRecordingSpeed(videoPath, 1.5);

		expect(error).toMatch(/^ffmpeg failed: /);
		expect(statSync(videoPath).size).toBe("not a video".length);
	});
});
