import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'

const rootDir = resolve(__dirname, '../..')

function readRepoFile(relPath: string): string {
  return readFileSync(resolve(rootDir, relPath), 'utf8')
}

describe('cross-platform release & CI configuration', () => {
  it('keeps @types/* packages out of runtime dependencies in package.json', () => {
    const pkg = JSON.parse(readRepoFile('package.json')) as {
      dependencies?: Record<string, string>
      devDependencies?: Record<string, string>
    }
    const typeDepsInRuntime = Object.keys(pkg.dependencies ?? {}).filter((name) => name.startsWith('@types/'))
    expect(typeDepsInRuntime).toEqual([])
    expect(pkg.devDependencies?.['@types/ws']).toBeTruthy()
  })

  it('uses unified com.eleven0215.botloft identifiers across desktop, iOS, and Android', () => {
    const electronBuilder = readRepoFile('electron-builder.config.cjs')
    expect(electronBuilder).toContain("appId: 'com.eleven0215.botloft'")

    const iosProjectYml = readRepoFile('ios/BotLoft/project.yml')
    expect(iosProjectYml).toContain('bundleIdPrefix: com.eleven0215')
    expect(iosProjectYml).toContain('PRODUCT_BUNDLE_IDENTIFIER: com.eleven0215.botloft.ios')
    expect(iosProjectYml).toContain('PRODUCT_BUNDLE_IDENTIFIER: com.eleven0215.botloft.ios.tests')
    expect(iosProjectYml).toContain('CFBundleURLName: com.eleven0215.botloft.pair')
    expect(iosProjectYml).toContain('- botloft')
    expect(iosProjectYml).toContain('- botark')

    const iosPlist = readRepoFile('ios/BotLoft/Resources/Info.plist')
    expect(iosPlist).toContain('<string>com.eleven0215.botloft.pair</string>')
    expect(iosPlist).toContain('<string>botloft</string>')
    expect(iosPlist).toContain('<string>botark</string>')

    const iosPbxproj = readRepoFile('ios/BotLoft/BotLoft.xcodeproj/project.pbxproj')
    expect(iosPbxproj).toContain('PRODUCT_BUNDLE_IDENTIFIER = com.eleven0215.botloft.ios;')
    expect(iosPbxproj).toContain('PRODUCT_BUNDLE_IDENTIFIER = com.eleven0215.botloft.ios.tests;')
    expect(iosPbxproj).not.toContain('com.qybaihe.')

    const androidGradle = readRepoFile('android/BotLoft/app/build.gradle.kts')
    expect(androidGradle).toContain('namespace = "com.eleven0215.botloft"')
    expect(androidGradle).toContain('applicationId = "com.eleven0215.botloft"')
  })

  it('reads IPA version dynamically and uses current GitHub Actions in ios-ipa.yml', () => {
    const iosWorkflow = readRepoFile('.github/workflows/ios-ipa.yml')
    expect(iosWorkflow).toContain('runs-on: macos-26-intel')
    expect(iosWorkflow).toContain('maxim-lobanov/setup-xcode@v1')
    expect(iosWorkflow).toContain('actions/checkout@v7')
    expect(iosWorkflow).toContain('actions/upload-artifact@v7')
    expect(iosWorkflow).toContain("require('./package.json').version")
    expect(iosWorkflow).not.toMatch(/BotLoft-\d+\.\d+\.\d+-unsigned\.ipa/)
  })
})
