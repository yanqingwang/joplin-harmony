// HarmonyOS image picker shim. Opens the system photo picker through the
// JoplinImagePicker TurboModule, which copies the selected images into the app
// cache and returns readable sandbox paths.
import { TurboModuleRegistry } from 'react-native';

const nativePicker = TurboModuleRegistry.get('JoplinImagePicker');

export const AssetRepresentationMode = { AUTO: 'auto', COMPATIBLE: 'compatible', CURRENT: 'current' };

const errorResponse = (message) => ({
	didCancel: false,
	errorCode: 'UNABLE_TO_OPEN_FILE_TYPE',
	errorMessage: message,
	assets: [],
});

export const launchImageLibrary = async (options = {}) => {
	if (!nativePicker) return errorResponse('Picking images is not available on HarmonyOS yet');
	try {
		const limit = options.selectionLimit && options.selectionLimit > 0 ? options.selectionLimit : 1;
		const raw = await nativePicker.pickImages(limit);
		const files = JSON.parse(raw || '[]');
		if (files.length === 0) return { didCancel: true, assets: [] };
		return {
			didCancel: false,
			assets: files.map((file) => ({
				uri: file.uri,
				type: file.type,
				fileName: file.fileName,
				width: 0,
				height: 0,
			})),
		};
	} catch (error) {
		return errorResponse(error && error.message ? error.message : 'Unable to open the image picker');
	}
};

export const launchCamera = async () => errorResponse('Taking photos with the image picker is not available on HarmonyOS');
