// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

export default defineConfig({
	site: 'https://sting.kevinformatics.com',
	// These used to be pages of their own.
	redirects: {
		'/getting-started': '/#get-started',
		'/why-sting': '/#why-sting',
	},
	integrations: [
		starlight({
			title: 'Sting',
			logo: { light: './src/assets/sting-day.png', dark: './src/assets/sting-night.png', alt: '' },
			social: [{ icon: 'github', label: 'GitHub', href: 'https://github.com/kevinwuhoo/sting' }],
			customCss: ['./src/styles.css'],
			components: { Hero: './src/components/Hero.astro', SocialIcons: './src/components/SocialIcons.astro' },
			expressiveCode: {
				// No imitation terminal window around commands.
				defaultProps: { frame: 'none' },
				styleOverrides: {
					borderRadius: '0.625rem',
					borderColor: 'var(--code-border)',
					codeBackground: 'var(--code-bg)',
					codePaddingBlock: '1rem',
					codePaddingInline: '1.25rem',
					codeFontSize: '0.875rem',
					frames: { frameBoxShadowCssValue: 'none' },
				},
			},
			favicon: '/favicon.png',
			description: 'User guide for Sting, a native macOS editor with live preview.',
			sidebar: [
				{ label: 'Start here', slug: 'index' },
				{
					label: 'Guides',
					items: [
						'guides/editing',
						'guides/formatting',
						'guides/tables',
						'guides/writing-markdown',
						'guides/images-and-links',
						'guides/files',
						'guides/themes',
						'guides/folders',
						'guides/command-line',
						'guides/vim-keys',
						'guides/settings',
						'guides/updates',
					],
				},
				{
					label: 'Reference',
					items: ['reference/keyboard-shortcuts', 'reference/speed', 'reference/known-limits', 'reference/changelog'],
				},
			],
		}),
	],
});
