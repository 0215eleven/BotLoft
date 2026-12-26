#!/usr/bin/env python3
"""Capture faithful web counterparts of the app's SwiftUI screens."""
import asyncio
from pathlib import Path
import shutil
from urllib.parse import urlencode
from playwright.async_api import async_playwright

HERE = Path(__file__).resolve().parent
OUT = HERE / 'ui-frames'

async def main():
    OUT.mkdir(exist_ok=True)
    async with async_playwright() as pw:
        browser = await pw.chromium.launch(executable_path=shutil.which('google-chrome') or shutil.which('chromium'), headless=True, args=['--no-sandbox', '--allow-file-access-from-files'])
        page = await browser.new_page(viewport={'width': 390, 'height': 844}, device_scale_factor=2)
        for scene in ['agents', 'rooms', 'chat', 'room', 'modes', 'settings']:
            for theme in (['light', 'dark'] if scene in ('chat','room','settings') else ['light']):
                for step in (range(11) if scene in ('chat','room') else range(4) if scene == 'modes' else range(1)):
                    query={'scene':scene,'theme':theme,'progress':step/10,'mode':step if scene=='modes' else 2}
                    await page.goto((HERE/'interface.html').as_uri()+'?'+urlencode(query))
                    await page.locator('.screen').screenshot(path=str(OUT/f'{scene}-{theme}-{step:02}.png'))
                    print(f'{scene}-{theme}-{step:02}',flush=True)
        await browser.close()

if __name__ == '__main__': asyncio.run(main())
