import {themes as prismThemes} from 'prism-react-renderer';
import type {Config} from '@docusaurus/types';
import type * as Preset from '@docusaurus/preset-classic';
import remarkMath from 'remark-math';
import rehypeKatex from 'rehype-katex';

const logo = 'img/convert-pheno-mark.png';

const config: Config = {
  title: 'Convert-Pheno Documentation',
  tagline: 'Convert clinical and phenotypic data between file formats',
  favicon: logo,
  url: 'https://cnag-biomedical-informatics.github.io',
  baseUrl: '/convert-pheno/',
  organizationName: 'CNAG-Biomedical-Informatics',
  projectName: 'convert-pheno',
  onBrokenLinks: 'throw',
  onBrokenAnchors: 'throw',
  markdown: {
    mermaid: true,
    hooks: {
      onBrokenMarkdownLinks: 'throw',
    },
  },
  i18n: {
    defaultLocale: 'en',
    locales: ['en'],
  },
  presets: [
    [
      'classic',
      {
        docs: {
          sidebarPath: './sidebars.ts',
          routeBasePath: '/',
          remarkPlugins: [remarkMath],
          rehypePlugins: [rehypeKatex],
        },
        blog: false,
        theme: {
          customCss: './src/css/custom.css',
        },
      } satisfies Preset.Options,
    ],
  ],
  themes: [
    '@docusaurus/theme-mermaid',
    [
      '@easyops-cn/docusaurus-search-local',
      {
        hashed: true,
        language: ['en'],
        indexDocs: true,
        indexBlog: false,
        docsRouteBasePath: '/',
      },
    ],
  ],
  themeConfig: {
    image: logo,
    colorMode: {
      respectPrefersColorScheme: true,
    },
    navbar: {
      title: 'Convert-Pheno',
      logo: {
        alt: 'Convert-Pheno',
        src: logo,
      },
      items: [
        {
          type: 'docSidebar',
          sidebarId: 'docsSidebar',
          position: 'left',
          label: 'Docs',
        },
        {
          to: '/download-and-installation',
          label: 'Install',
          position: 'left',
        },
        {
          to: '/graphical-interface',
          label: 'Desktop',
          position: 'left',
        },
        {
          to: '/use-as-a-command-line-interface',
          label: 'CLI',
          position: 'left',
        },
        {
          to: '/use-as-an-api',
          label: 'API',
          position: 'left',
        },
        {
          href: 'https://github.com/CNAG-Biomedical-Informatics/convert-pheno',
          label: 'GitHub',
          position: 'right',
        },
      ],
    },
    footer: {
      style: 'dark',
      links: [
        {
          title: 'Docs',
          items: [
            {
              label: 'Overview',
              to: '/overview',
            },
            {
              label: 'Supported Formats',
              to: '/supported-formats',
            },
            {
              label: 'Video tutorials',
              to: '/video-tutorials',
            },
            {
              label: 'Troubleshooting',
              to: '/troubleshooting',
            },
          ],
        },
        {
          title: 'Project',
          items: [
            {
              label: 'Repository',
              href: 'https://github.com/CNAG-Biomedical-Informatics/convert-pheno',
            },
            {
              label: 'CPAN',
              href: 'https://metacpan.org/pod/Convert::Pheno',
            },
            {
              label: 'Cite Convert-Pheno',
              to: '/citation',
            },
            {
              label: 'CNAG',
              href: 'https://www.cnag.eu',
            },
          ],
        },
      ],
      copyright: 'Copyright © 2022-2026 Manuel Rueda, CNAG.',
    },
    prism: {
      additionalLanguages: ['perl'],
      theme: prismThemes.github,
      darkTheme: prismThemes.dracula,
    },
  } satisfies Preset.ThemeConfig,
};

export default config;
