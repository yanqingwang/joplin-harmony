import { Platform } from 'react-native';
import shim from '@joplin/lib/shim';
import { PackageInfo } from '@joplin/lib/versionInfo';
import ReactNativeVersionInfo from 'react-native-version-info';
const basePackageInfo = require('../packageInfo.js');

const getPackageInfo = (): PackageInfo => {
	const version = shim.appVersion();
	const isHarmony = (Platform.OS as string) === 'harmony';
	return {
		...basePackageInfo,

		// Android, iOS, and Web have independent versions -- fetch this
		// information at runtime:
		description: isHarmony ? 'Unofficial community port of Joplin' : basePackageInfo.description,
		name: isHarmony ? 'Joplin (Unofficial)' : 'Joplin Mobile',
		version,
		build: {
			appId: ReactNativeVersionInfo.bundleIdentifier,
		},
	};
};

export default getPackageInfo;
