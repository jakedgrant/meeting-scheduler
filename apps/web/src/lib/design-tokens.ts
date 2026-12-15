// Meetful's colors, read from the shared token file that also feeds the iPhone and Android apps.
// Pages style with the --mf-* CSS variables in styles/tokens.css; this is for places CSS can't
// reach, like the browser's theme color.
import tokens from '../../../../packages/shared-config/design-tokens.json'

export const designTokens = tokens
