// react-native-safe-area-context's provider is a native Fabric view, so on
// RNOH it never reports insets and its children stay unmounted (blank app).
// Joplin only needs the hooks/context, so answer from RNOH's core safe-area
// module, which reads the window avoid areas (status bar, cutout, navigation
// indicator) before the RN instance starts and emits changes on rotation/fold.
//
// EntryAbility asks for a non-immersive window, so the window manager keeps the
// window below the status bar: the app window starts where the status bar ends.
// RNOH keeps reporting the status bar as an avoid area anyway, and applying that
// top inset would shift every screen down by a second status bar. Windows that
// stay immersive (free-window state ignores the non-immersive request) are
// handled natively by Index.ets, which pads the RN surface by the window avoid
// area before any JS runs. The top inset is therefore always 0.
//
// The bottom is different: the app draws edge to edge there, so it must keep
// its own controls above the navigation bar. RNOH can report zero insets when
// the values are first read before the window has finished laying out, and the
// navigation indicator region is easy to miss entirely, which would leave
// bottom toolbars and dialogs under the navigation bar. Clamp the bottom to the
// HarmonyOS navigation region (28 vp — AppGallery rejects bottom controls that
// avoid it by less than 28 vp), keep larger real values as reported, and
// re-read after the first frame.
const React = require('react');
const { AppState, DeviceEventEmitter, Dimensions, TurboModuleRegistry, useWindowDimensions, View } = require('react-native');

const SAFE_AREA_CHANGE_EVENT = 'SAFE_AREA_INSETS_CHANGE';
const MIN_BOTTOM_INSET = 30;

const normalizeInsets = (value) => {
	if (!value || typeof value.top !== 'number') return null;
	const bottom = typeof value.bottom === 'number' ? value.bottom : 0;
	return {
		top: 0,
		right: typeof value.right === 'number' ? value.right : 0,
		bottom: Math.max(bottom, MIN_BOTTOM_INSET),
		left: typeof value.left === 'number' ? value.left : 0,
	};
};

const getInsets = () => {
	try {
		const safeAreaModule = TurboModuleRegistry.get('SafeAreaTurboModule');
		const insets = safeAreaModule ? normalizeInsets(safeAreaModule.getInitialInsets()) : null;
		if (insets) return insets;
	} catch (error) {
		// Module unavailable (tests or a different RNOH version): fall back.
	}
	return { top: 0, right: 0, bottom: MIN_BOTTOM_INSET, left: 0 };
};

const getFrame = () => {
	const { width, height } = Dimensions.get('window');
	return { x: 0, y: 0, width, height };
};

const SafeAreaInsetsContext = React.createContext(getInsets());
const SafeAreaFrameContext = React.createContext(getFrame());

const SafeAreaProvider = ({ children }) => {
	const { width, height } = useWindowDimensions();
	const [insets, setInsets] = React.useState(getInsets);

	React.useEffect(() => {
		const subscription = DeviceEventEmitter.addListener(SAFE_AREA_CHANGE_EVENT, (value) => {
			const nextInsets = normalizeInsets(value);
			if (nextInsets) setInsets(nextInsets);
		});
		return () => subscription.remove();
	}, []);

	// The first read can happen before the window manager knows the system bar
	// sizes; re-read once the app is running and whenever it returns to the
	// foreground.
	React.useEffect(() => {
		const refresh = () => setInsets(getInsets());
		const timer = setTimeout(refresh, 1000);
		const subscription = AppState.addEventListener('change', (state) => {
			if (state === 'active') refresh();
		});
		return () => {
			clearTimeout(timer);
			subscription.remove();
		};
	}, []);

	React.useEffect(() => {
		setInsets(getInsets());
	}, [width, height]);

	const frame = { x: 0, y: 0, width, height };
	return React.createElement(SafeAreaFrameContext.Provider, { value: frame },
		React.createElement(SafeAreaInsetsContext.Provider, { value: insets }, children));
};

const useSafeAreaInsets = () => React.useContext(SafeAreaInsetsContext) || getInsets();
const useSafeAreaFrame = () => React.useContext(SafeAreaFrameContext) || getFrame();

const SafeAreaView = ({ style, children, ...rest }) => {
	const insets = useSafeAreaInsets();
	const padding = {
		paddingTop: insets.top,
		paddingRight: insets.right,
		paddingBottom: insets.bottom,
		paddingLeft: insets.left,
	};
	return React.createElement(View, { ...rest, style: [style, padding] }, children);
};

const initialWindowMetrics = { frame: getFrame(), insets: getInsets() };

module.exports = {
	SafeAreaProvider,
	SafeAreaView,
	SafeAreaInsetsContext,
	SafeAreaFrameContext,
	useSafeAreaInsets,
	useSafeAreaFrame,
	initialWindowMetrics,
};
