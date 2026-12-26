// HarmonyOS document picker shim. Opens the system file picker through the
// JoplinDocumentPicker TurboModule, which copies the selected documents into
// the app cache and returns readable sandbox paths.
import { TurboModuleRegistry } from 'react-native';

const nativePicker = TurboModuleRegistry.get('JoplinDocumentPicker');

export const errorCodes = {
	OPERATION_CANCELED: 'OPERATION_CANCELED',
	IN_PROGRESS: 'ASYNC_OP_IN_PROGRESS',
	UNABLE_TO_OPEN_FILE_TYPE: 'UNABLE_TO_OPEN_FILE_TYPE',
};

const unavailable = () => {
	const error = new Error('Picking documents is not available on HarmonyOS yet');
	error.code = errorCodes.UNABLE_TO_OPEN_FILE_TYPE;
	return error;
};

export const pick = async (options) => {
	if (!nativePicker) throw unavailable();
	const multiple = Boolean(options && options.allowMultiSelection);
	const maxCount = options && options.maxSelectNumber ? options.maxSelectNumber : (multiple ? 100 : 1);
	const raw = await nativePicker.pick(multiple, maxCount);
	const files = JSON.parse(raw || '[]');
	return files.map((file) => ({
		uri: file.uri,
		name: file.name,
		type: file.type,
		size: null,
	}));
};

export const pickDirectory = async () => {
	throw unavailable();
};

export const isErrorWithCode = (error) => Boolean(error && error.code);
