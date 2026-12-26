// HarmonyOS expo-audio shim. Recording is handled by the JoplinAudioRecorder
// TurboModule, which uses the system AVRecorder and the microphone permission.
import { useEffect, useRef, useState } from 'react';
import { TurboModuleRegistry } from 'react-native';

const nativeRecorder = TurboModuleRegistry.get('JoplinAudioRecorder');

export const AudioQuality = { LOW: 'low', MEDIUM: 'medium', HIGH: 'high' };
export const IOSOutputFormat = { MPEG4AAC: 'aac ' };

const permissionResult = (granted, canAskAgain = true) => ({
	granted,
	status: granted ? 'granted' : 'denied',
	canAskAgain,
});

export const getRecordingPermissionsAsync = async () => {
	if (!nativeRecorder) return permissionResult(false, false);
	try {
		return permissionResult(await nativeRecorder.hasPermission());
	} catch (error) {
		return permissionResult(false, false);
	}
};

export const requestRecordingPermissionsAsync = async () => {
	if (!nativeRecorder) return permissionResult(false, false);
	try {
		return permissionResult(await nativeRecorder.requestPermission());
	} catch (error) {
		return permissionResult(false, false);
	}
};

export const requestNotificationPermissionsAsync = async () => permissionResult(true);
export const setAudioModeAsync = async () => {};

export const useAudioRecorder = () => {
	const recorderRef = useRef(null);
	if (!recorderRef.current) {
		const recorder = {
			uri: null,
			isRecording: false,
			startTime: 0,
			lastDuration: 0,
			startPromise: null,
			prepareToRecordAsync: async () => {
				if (!nativeRecorder) throw new Error('Recording is not available on HarmonyOS yet');
				recorder.uri = null;
				recorder.isRecording = false;
				recorder.startTime = 0;
				recorder.lastDuration = 0;
				recorder.startPromise = null;
				recorder.uri = await nativeRecorder.prepare();
			},
			record: () => {
				if (!nativeRecorder) throw new Error('Recording is not available on HarmonyOS yet');
				recorder.isRecording = true;
				recorder.startTime = Date.now();
				recorder.lastDuration = 0;
				recorder.startPromise = nativeRecorder.start();
				// The caller does not await record(), so mark the failure here and let
				// stop() surface the rejection.
				recorder.startPromise.catch(() => {
					recorder.isRecording = false;
				});
			},
			stop: async () => {
				if (!nativeRecorder) return;
				try {
					if (recorder.startPromise) await recorder.startPromise;
					const path = await nativeRecorder.stop();
					if (path) recorder.uri = path;
				} finally {
					if (recorder.startTime) recorder.lastDuration = Date.now() - recorder.startTime;
					recorder.isRecording = false;
					recorder.startPromise = null;
				}
			},
			pause: () => {},
			getState: () => ({
				isRecording: recorder.isRecording,
				durationMillis: recorder.isRecording ? Date.now() - recorder.startTime : recorder.lastDuration,
				canRecord: Boolean(nativeRecorder),
			}),
		};
		recorderRef.current = recorder;
	}
	return recorderRef.current;
};

export const useAudioRecorderState = (recorder, interval = 500) => {
	const [state, setState] = useState(() => recorder.getState());
	useEffect(() => {
		const update = () => {
			const next = recorder.getState();
			setState(prev => (
				prev.isRecording === next.isRecording && prev.durationMillis === next.durationMillis && prev.canRecord === next.canRecord
					? prev
					: next
			));
		};
		update();
		const timer = setInterval(update, Math.max(50, interval || 500));
		return () => clearInterval(timer);
	}, [recorder, interval]);
	return state;
};
