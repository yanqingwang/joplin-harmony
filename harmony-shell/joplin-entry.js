import { AppRegistry, View, Text } from 'react-native';
import React from 'react';

require('../packages/app-mobile/utils/initReact');
require('./polyfills/intl');
require('../packages/app-mobile/utils/polyfills');



const Root = require('../packages/app-mobile/root').default;

// The native side already painted the status-bar strip with the persisted
// theme colour; the SafeEntry error page must use the same background or the
// strip is "separately cut" (UX 2.2.6), and its text must clear UX 2.1.4.1
// contrast on that background.
const startupPalette = (initialPropsBackground) => {
	let background = initialPropsBackground || '#ffffff';
	if (!initialPropsBackground) {
		try {
			const systemBars = global.TurboModuleRegistry ?
				global.TurboModuleRegistry.get('JoplinSystemBars') :
				require('react-native').TurboModuleRegistry.get('JoplinSystemBars');
			const theme = JSON.parse(systemBars?.getStartupTheme() ?? '');
			if (theme && theme.backgroundColor) background = theme.backgroundColor;
		} catch (error) {
			// Keep the light fallback.
		}
	}
	const match = /^#([0-9a-fA-F]{6})$/.exec(background);
	if (!match) return { background, title: '#cc2b2b', body: '#333333', faded: '#555555' };
	const lin = [0, 2, 4].map(i => {
		const c = parseInt(match[1].slice(i, i + 2), 16) / 255;
		return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
	});
	const luminance = 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2];
	return luminance < 0.5 ?
		{ background, title: '#ff6659', body: '#dddddd', faded: '#9E9E9E' } :
		{ background, title: '#cc2b2b', body: '#333333', faded: '#555555' };
};

// react-redux 8.1.3 seeds subscription batching with react-native's
// unstable_batchedUpdates, which React Native 0.86 no longer exports, so batch
// ends up undefined and every store notification throws.
require('react-redux');
require('react-redux/lib/utils/batch').setBatch(fn => fn());

class SafeEntry extends React.Component {
	state = { error: null, errorInfo: '' };

	static getDerivedStateFromError(error) {
		return { error, errorInfo: `${error}` };
	}

	componentDidCatch(error, info) {
		console.warn('Caught:', error, info?.componentStack);
	}

	render() {
		if (this.state.error) {
			const fg = startupPalette(this.props && this.props.joplinStartupBackground);
			return React.createElement(View,
				{ style: { flex: 1, padding: 20, backgroundColor: fg.background, justifyContent: 'center' } },
				React.createElement(Text, { style: { fontSize: 18, color: fg.title, fontWeight: 'bold' } },
					'Joplin (Unofficial) Error'),
				React.createElement(Text, { style: { fontSize: 14, color: fg.body, marginTop: 10 } },
					this.state.errorInfo),
				React.createElement(Text, { style: { fontSize: 12, color: fg.faded, marginTop: 10 } },
					this.state.error?.stack || ''),
			);
		}
		return React.createElement(Root, this.props);
	}
}

AppRegistry.registerComponent('JoplinHarmony', () => SafeEntry);
