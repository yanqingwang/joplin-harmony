// HarmonyOS has no react-native-image-picker port in this build. Reject the
// picker call with the documented "unable to open" shape used by the other
// HarmonyOS file-picker shims; callers surface the message to the user.
export const launchImageLibrary = async () => {
	const error = new Error('Picking images is not available on HarmonyOS yet');
	error.code = 'UNABLE_TO_OPEN_FILE_TYPE';
	return { didCancel: false, errorCode: error.code, errorMessage: error.message, assets: [] };
};

export const launchCamera = launchImageLibrary;

export const AssetRepresentationMode = { AUTO: 'auto', COMPATIBLE: 'compatible', CURRENT: 'current' };
