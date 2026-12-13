// HarmonyOS expo-camera shim. RNOH has no camera preview component, so the
// expo CameraView is replaced by a placeholder that opens the HarmonyOS system
// camera through the JoplinCamera TurboModule when the shutter is pressed.
// Barcode scanning is not available.
import * as React from 'react';
import { Text, StyleSheet, TurboModuleRegistry, View } from 'react-native';
import { _ } from '@joplin/lib/locale';

const cameraModule = TurboModuleRegistry.get('JoplinCamera');

export const BarcodeSettings = {};
export const CameraMountError = {};
export const CameraRatio = { '4:3': '4:3', '16:9': '16:9' };

const permissionGranted = { granted: true, status: 'granted', canAskAgain: true };
const permissionDenied = { granted: false, status: 'denied', canAskAgain: false };

const askPermission = async () => (cameraModule ? permissionGranted : permissionDenied);

const styles = StyleSheet.create({
	root: {
		backgroundColor: '#000000',
		alignItems: 'center',
		justifyContent: 'center',
		padding: 24,
	},
	hint: {
		color: '#FFFFFF',
		fontSize: 16,
		textAlign: 'center',
	},
});

export const CameraView = React.forwardRef((props, ref) => {
	const takePictureAsync = React.useCallback(async () => {
		if (!cameraModule) return null;
		try {
			const uri = await cameraModule.takePhoto(props.facing === 'front');
			return uri ? { uri, type: 'image/jpg' } : null;
		} catch (error) {
			// Cancelling the system camera resolves to null; the caller already
			// handles a missing picture.
			return null;
		}
	}, [props.facing]);

	React.useImperativeHandle(ref, () => ({
		pausePreview: async () => {},
		resumePreview: async () => {},
		takePictureAsync,
	}), [takePictureAsync]);

	return React.createElement(
		View,
		{ style: [styles.root, props.style] },
		React.createElement(
			Text,
			{ style: styles.hint },
			_('Press the shutter button to take a photo with the system camera.'),
		),
	);
});

export const useCameraPermissions = () => [
	cameraModule ? permissionGranted : permissionDenied,
	askPermission,
];
