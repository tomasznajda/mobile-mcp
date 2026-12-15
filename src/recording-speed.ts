import fs from "node:fs";
import { execFile, spawnSync } from "node:child_process";
import { promisify } from "node:util";

export const DEFAULT_RECORDING_SPEED = 1.5;
export const MIN_RECORDING_SPEED = 0.25;
export const MAX_RECORDING_SPEED = 4;

const FFMPEG_TIMEOUT_MS = 2 * 60 * 1000;

// an MCP client may start the server without Homebrew on its PATH
const FFMPEG_CANDIDATES = ["ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"];

const execFileAsync = promisify(execFile);

const findFfmpeg = (): string | undefined =>
	FFMPEG_CANDIDATES.find(candidate => spawnSync(candidate, ["-version"], { stdio: "ignore" }).status === 0);

const lastLine = (text: string): string =>
	text.trim().split("\n").pop() || "no error output";

/**
 * Changes how fast the MP4 at `videoPath` plays, in place.
 * Returns why the video was left at real time, or undefined when it was changed (or `speed` is 1).
 */
export const changeRecordingSpeed = async (videoPath: string, speed: number): Promise<string | undefined> => {
	if (speed === 1) {
		return undefined;
	}

	const ffmpeg = findFfmpeg();
	if (!ffmpeg) {
		return "ffmpeg was not found";
	}

	const changedPath = `${videoPath}.speed.mp4`;
	try {
		// -itsscale rescales the timestamps, so the frames are copied as they are instead of re-encoded
		await execFileAsync(ffmpeg, ["-v", "error", "-y", "-itsscale", String(1 / speed), "-i", videoPath, "-map", "0", "-c", "copy", changedPath], { timeout: FFMPEG_TIMEOUT_MS });
		fs.renameSync(changedPath, videoPath);
		return undefined;
	} catch (error: any) {
		fs.rmSync(changedPath, { force: true });
		return `ffmpeg failed: ${lastLine(error.stderr || error.message || "")}`;
	}
};
