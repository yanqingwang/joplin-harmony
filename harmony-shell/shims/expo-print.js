// HarmonyOS has no expo-print native module in this build. Fail with the
// same error code the print UI treats as a dismissed print sheet so the
// action exits cleanly instead of crashing the bundle.
const notSupported = () => {
	const error = new Error('Printing is not available on HarmonyOS yet');
	error.code = 'ERR_PRINT_INCOMPLETE';
	throw error;
};

export const printAsync = async () => notSupported();
export const printToFileAsync = async () => notSupported();
