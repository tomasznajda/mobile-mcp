import fs from "node:fs";
import path from "node:path";
import { ChildProcess, spawn, spawnSync } from "node:child_process";
import { setTimeout as sleep } from "node:timers/promises";

import { ActionableError } from "./robot";
import { Mobilecli } from "./mobilecli";

// mobilecli records a real iPhone only through an on-device broadcast prompt,
// so real iPhones are recorded from the Mac side instead, the way QuickTime does
const RECORDER_PACKAGE = path.join(__dirname, "..", "ios-screen-record");
const RECORDER_PATH = path.join(RECORDER_PACKAGE, ".build", "release", "ios-screen-record");

// the recorder gives up by itself after 15 s without a frame; waiting longer
// than that means macOS is holding it on a Camera permission prompt
const START_TIMEOUT_MS = 60000;

const RESYNC_ATTEMPTS = 5;
const RESYNC_CHECK_TIMEOUT_MS = 5000;

const lastError = (stderr: string): string => {
	const errors = stderr.split("\n").filter(line => line.startsWith("error: "));
	return errors.length > 0 ? errors[errors.length - 1].substring("error: ".length) : "the recorder exited before the first frame";
};

const waitForFirstFrame = (child: ChildProcess): Promise<void> => new Promise((resolve, reject) => {
	let stderr = "";

	const finish = (error?: Error) => {
		clearTimeout(timeout);
		child.stderr?.off("data", onData);
		child.off("exit", onExit);
		child.off("error", onError);
		if (error) {
			reject(error);
		} else {
			resolve();
		}
	};

	const onData = (chunk: Buffer) => {
		stderr += chunk.toString();
		if (stderr.includes("recording started")) {
			finish();
		}
	};

	const onExit = () => finish(new ActionableError(`Could not start recording the iPhone: ${lastError(stderr)}`));
	const onError = (error: Error) => finish(error);

	const timeout = setTimeout(() => {
		child.kill("SIGKILL");
		finish(new ActionableError("Could not start recording the iPhone within 60 s. Check that the app running mobile-mcp has Camera access in System Settings › Privacy & Security › Camera."));
	}, START_TIMEOUT_MS);

	child.stderr?.on("data", onData);
	child.on("exit", onExit);
	child.on("error", onError);
});

// SIGKILL: on SIGTERM the daemon waits for its in-flight requests, which hang on a dead tunnel
const killMobilecliDaemon = (): void => {
	spawnSync("pkill", ["-9", "-f", "mobilecli-darwin-[a-z0-9]+ daemon"]);
};

// stdio stays ignored: a daemon started by this command would otherwise inherit the pipes
// and keep the check from ending at its timeout
const mobilecliAnswers = (mobilecli: Mobilecli, device: string): Promise<boolean> => new Promise(resolve => {
	const child = mobilecli.spawnCommand(["dump", "ui", "--device", device]);
	const timeout = setTimeout(() => {
		child.kill("SIGKILL");
		resolve(false);
	}, RESYNC_CHECK_TIMEOUT_MS);

	child.on("exit", code => {
		clearTimeout(timeout);
		resolve(code === 0);
	});

	child.on("error", () => {
		clearTimeout(timeout);
		resolve(false);
	});
});

/**
 * Starting the capture and ending the recorder process each briefly reconnect the iPhone's
 * USB link. A mobilecli daemon that was running across the reconnect keeps a dead tunnel
 * and its commands hang, so start a fresh one and wait until it answers for `device`.
 */
export const resyncMobilecli = async (mobilecli: Mobilecli, device: string): Promise<void> => {
	for (let attempt = 1; attempt <= RESYNC_ATTEMPTS; attempt++) {
		killMobilecliDaemon();
		await sleep(300);
		if (await mobilecliAnswers(mobilecli, device)) {
			return;
		}

		await sleep(700);
	}
};

/**
 * Starts recording a USB-connected iPhone with the bundled ios-screen-record and
 * resolves once the first frame has arrived and mobilecli answers again. The returned
 * process saves the video to `outputPath` when it gets SIGINT or `timeLimit` runs out.
 */
export const startIphoneRecording = async (mobilecli: Mobilecli, device: string, outputPath: string, timeLimit?: number): Promise<ChildProcess> => {
	if (!fs.existsSync(RECORDER_PATH)) {
		throw new ActionableError(`ios-screen-record is not built. Run "npm run build:ios-screen-record" in ${path.dirname(RECORDER_PACKAGE)}.`);
	}

	const args = ["--udid", device, "-o", outputPath];
	if (timeLimit !== undefined) {
		args.push("--duration", String(timeLimit));
	}

	const child = spawn(RECORDER_PATH, args, { stdio: ["ignore", "ignore", "pipe"] });
	try {
		await waitForFirstFrame(child);
	} catch (error) {
		await resyncMobilecli(mobilecli, device);
		throw error;
	}

	child.stderr?.resume();
	await resyncMobilecli(mobilecli, device);
	return child;
};
