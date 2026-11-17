import sys
import time
from tbselenium.tbdriver import TorBrowserDriver
from selenium.webdriver.firefox.options import Options
from selenium.webdriver.support.ui import WebDriverWait

TBB_PATH = "UNDEF"

CACHE_DISABLED_PREFS = {
    "browser.cache.disk.enable": False,
    "browser.cache.memory.enable": False,
    "browser.cache.offline.enable": False,
    "network.http.use-cache": False,
    "media.cache_size": 0,
}


def perform_search(search_url):
    if TBB_PATH == "UNDEF":
        print("tor browser path not defined")
        return

    options = Options()
    options.add_argument("--headless")

    print("[*] Launching Tor Browser with disabled cache...")
    with TorBrowserDriver(TBB_PATH, pref_dict=CACHE_DISABLED_PREFS, options=options) as driver:
        print(f"[*] Navigating to: {search_url}")
        driver.load_url(search_url)
        try:
            WebDriverWait(driver, 90).until(
                lambda d: d.execute_script(
                    "return document.readyState") == "complete"
            )
        except Exception:
            pass
        time.sleep(1.5)

        print("[*] Search complete.")


if __name__ == "__main__":
    url = sys.argv[1] if len(sys.argv) > 1 else "https://check.torproject.org"
    TBB_PATH = sys.argv[2] if len(
        sys.argv) > 2 else print("Install tbselenium")
    perform_search(url)
