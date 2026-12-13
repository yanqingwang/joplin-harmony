import { fileUriToPath } from '@joplin/utils/url';
import { Image as NativeImage, Platform, TurboModuleRegistry, TurboModule } from 'react-native';
import fileToImage from './fileToImage.web';

interface ImageDimensions {
	width: number;
	height: number;
}

interface JoplinFileSystemModule extends TurboModule {
	getImageSize(path: string): Promise<string>;
}

const getImageDimensions = async (uri: string): Promise<ImageDimensions> => {
	if (uri.startsWith('/')) {
		uri = `file://${uri}`;
	}

	// On web, image files are stored using the Origin Private File System and need special
	// handling.
	const isFileUrl = uri.startsWith('file://');
	const path = isFileUrl ? fileUriToPath(uri) : uri;
	if (Platform.OS === 'web' && isFileUrl) {
		const image = await fileToImage(path);
		const size = { width: image.image.width, height: image.image.height };
		image.free();
		return size;
	}

	// HarmonyOS: RNOH's ImageLoader routes non-data URIs to its HTTP client,
	// which cannot read local files. Use the file-system module instead.
	if (Platform.OS === 'harmony' && path.startsWith('/')) {
		const fsModule = TurboModuleRegistry.get<JoplinFileSystemModule>('JoplinFileSystem');
		if (fsModule) {
			const size = JSON.parse(await fsModule.getImageSize(path)) as ImageDimensions;
			return { width: size.width, height: size.height };
		}
	}

	return new Promise((resolve, reject) => {
		NativeImage.getSize(
			uri,
			(width: number, height: number) => {
				resolve({ width: width, height: height });
			},
			(error: unknown) => {
				reject(error);
			},
		);
	});
};

export default getImageDimensions;
