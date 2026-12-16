/*
 * ESP32 + SwiftUI BLE Provisioning (Lite)
 *
 * Puts an ESP32 on Wi-Fi over Bluetooth LE with ESP-IDF's wifi_provisioning.
 * The iPhone app sends the network name and password over an encrypted
 * Security 1 session. Once the device has Wi-Fi details it skips setup and joins
 * the saved network on every boot. To set it up again: idf.py erase-flash.
 *
 * MIT License. See LICENSE.
 */

#include <stdbool.h>
#include <stdio.h>
#include "esp_event.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_netif.h"
#include "esp_wifi.h"
#include "nvs_flash.h"
#include "protocomm_ble.h"
#include "protocomm_security.h"
#include "wifi_provisioning/manager.h"
#include "wifi_provisioning/scheme_ble.h"

static const char *TAG = "lite";

/* Settings. The app must use the same PoP and service UUID. */
#define DEVICE_NAME_PREFIX "PROV_"
#define POP "abcd1234"
/* The manager tries to join this many times before it reports a failure.
 * Wi-Fi and BLE share the radio, so one missed scan should not count as "network not found". */
#define JOIN_ATTEMPTS 3

/* Service UUID 418B6440-FEEA-4E72-B7F0-8EA03DE44B2F, in the reversed byte order BLE expects.
 * The app looks only for devices with this UUID. */
static uint8_t s_service_uuid[16] = {
    0x2F, 0x4B, 0xE4, 0x3D, 0xA0, 0x8E, 0xF0, 0xB7,
    0x72, 0x4E, 0xEA, 0xFE, 0x40, 0x64, 0x8B, 0x41,
};

/* True once the device has working Wi-Fi details. Only then do we reconnect on our own:
 * during setup the provisioning manager handles joins and failures itself. */
static bool s_keep_connected = false;

static void on_event(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    if (base == WIFI_PROV_EVENT) {
        switch (id) {
        case WIFI_PROV_CRED_RECV: {
            const wifi_sta_config_t *sta = data;
            ESP_LOGI(TAG, "Got Wi-Fi details for \"%s\", joining", (const char *)sta->ssid);
            break;
        }
        case WIFI_PROV_CRED_FAIL: {
            wifi_prov_sta_fail_reason_t reason = WIFI_PROV_STA_AUTH_ERROR;
            wifi_prov_mgr_get_wifi_disconnect_reason(&reason);
            ESP_LOGW(TAG, "Could not join: %s. Waiting for new details from the app.",
                     reason == WIFI_PROV_STA_AUTH_ERROR ? "wrong password" : "network not found");
            /* Lets the app try again without a reboot. */
            wifi_prov_mgr_reset_sm_state_on_failure();
            break;
        }
        case WIFI_PROV_CRED_SUCCESS:
            ESP_LOGI(TAG, "Setup done");
            s_keep_connected = true;
            break;
        case WIFI_PROV_END:
            /* Stops BLE and frees its memory. */
            wifi_prov_mgr_deinit();
            break;
        default:
            break;
        }
    } else if (base == PROTOCOMM_TRANSPORT_BLE_EVENT && id == PROTOCOMM_TRANSPORT_BLE_CONNECTED) {
        ESP_LOGI(TAG, "Phone connected");
    } else if (base == PROTOCOMM_TRANSPORT_BLE_EVENT && id == PROTOCOMM_TRANSPORT_BLE_DISCONNECTED && data != NULL) {
        /* ESP-IDF posts this twice; only one has details (data != NULL). */
        ESP_LOGI(TAG, "Phone disconnected");
    } else if (base == PROTOCOMM_SECURITY_SESSION_EVENT) {
        if (id == PROTOCOMM_SECURITY_SESSION_SETUP_OK) {
            ESP_LOGI(TAG, "Secure session started");
        } else if (id == PROTOCOMM_SECURITY_SESSION_CREDENTIALS_MISMATCH) {
            ESP_LOGW(TAG, "Wrong PoP from the app");
        } else {
            ESP_LOGW(TAG, "Secure session failed");
        }
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_START && s_keep_connected) {
        esp_wifi_connect();
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_DISCONNECTED && s_keep_connected) {
        ESP_LOGW(TAG, "Wi-Fi lost, reconnecting");
        esp_wifi_connect();
    } else if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
        const ip_event_got_ip_t *got = data;
        ESP_LOGI(TAG, "Online. IP address: " IPSTR, IP2STR(&got->ip_info.ip));
    }
}

static void init_nvs(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        /* The NVS partition is full or from another ESP-IDF version: start it fresh. */
        ESP_ERROR_CHECK(nvs_flash_erase());
        err = nvs_flash_init();
    }
    ESP_ERROR_CHECK(err);
}

void app_main(void)
{
    init_nvs();
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    esp_netif_create_default_wifi_sta();
    wifi_init_config_t wifi_cfg = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&wifi_cfg));

    ESP_ERROR_CHECK(esp_event_handler_register(WIFI_PROV_EVENT, ESP_EVENT_ANY_ID, on_event, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(WIFI_EVENT, ESP_EVENT_ANY_ID, on_event, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(IP_EVENT, IP_EVENT_STA_GOT_IP, on_event, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(PROTOCOMM_TRANSPORT_BLE_EVENT, ESP_EVENT_ANY_ID, on_event, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(PROTOCOMM_SECURITY_SESSION_EVENT, ESP_EVENT_ANY_ID, on_event, NULL));

    wifi_prov_mgr_config_t prov_cfg = {
        .scheme = wifi_prov_scheme_ble,
        /* Frees all Bluetooth memory when setup is over. */
        .scheme_event_handler = WIFI_PROV_SCHEME_BLE_EVENT_HANDLER_FREE_BTDM,
        .wifi_prov_conn_cfg = { .wifi_conn_attempts = JOIN_ATTEMPTS },
    };
    ESP_ERROR_CHECK(wifi_prov_mgr_init(prov_cfg));

    bool provisioned = false;
    ESP_ERROR_CHECK(wifi_prov_mgr_is_provisioned(&provisioned));

    if (provisioned) {
        ESP_LOGI(TAG, "Wi-Fi details found, joining the saved network");
        wifi_prov_mgr_deinit();
        s_keep_connected = true;
        ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_STA));
        ESP_ERROR_CHECK(esp_wifi_start()); /* WIFI_EVENT_STA_START then calls esp_wifi_connect() */
        return;
    }

    /* Name the device after the last 3 bytes of its MAC, e.g. PROV_7028B4. */
    uint8_t mac[6];
    ESP_ERROR_CHECK(esp_read_mac(mac, ESP_MAC_WIFI_STA));
    char name[16];
    snprintf(name, sizeof(name), DEVICE_NAME_PREFIX "%02X%02X%02X", mac[3], mac[4], mac[5]);

    ESP_ERROR_CHECK(wifi_prov_scheme_ble_set_service_uuid(s_service_uuid));
    ESP_ERROR_CHECK(wifi_prov_mgr_start_provisioning(WIFI_PROV_SECURITY_1, POP, name, NULL));
    ESP_LOGI(TAG, "Advertising as %s. Open the app to set it up.", name);
}
