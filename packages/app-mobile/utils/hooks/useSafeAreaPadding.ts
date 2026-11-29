import { useMemo } from 'react';

import { useSafeAreaInsets } from 'react-native-safe-area-context';

const useSafeAreaPadding = () => {
	const safeAreaInsets = useSafeAreaInsets();
	return useMemo(() => {
		return {
			paddingTop: safeAreaInsets.top,
			paddingBottom: safeAreaInsets.bottom,
			paddingLeft: safeAreaInsets.left,
			paddingRight: safeAreaInsets.right,
		};
	}, [safeAreaInsets]);
};

export default useSafeAreaPadding;
