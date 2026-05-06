#include "Arduino_LED_Matrix.h"
#include "wifi_secrets.h"
#include <Arduino.h>
#include <WiFiS3.h>
#include <Adafruit_MPU6050.h>
#include <Adafruit_Sensor.h>

Adafruit_MPU6050 mpu;
ArduinoLEDMatrix matrix;

const uint32_t kHeartFrame[] = {0x02041040, 0x47e4a24a, 0x27e00000};

WiFiUDP udp;
constexpr int kUdpPort = 12345;
constexpr unsigned long kSampleIntervalMs = 100;
constexpr unsigned long kDiscoveryBroadcastIntervalMs = 2000;
constexpr size_t kMaxSplitTokens = 10;
constexpr size_t kMaxSubscribers = 8;
constexpr size_t kMaxUdpPacketBytes = 255;
constexpr int kCalibrationSamples = 100;
constexpr unsigned long kCalibrationDelayMs = 10;
constexpr unsigned long kSubscriberTimeoutMs = 300000;

struct UdpSubscriber {
    IPAddress ip;
    uint16_t port = 0;
    unsigned long lastSeenMs = 0;
    bool active = false;
};

float elapsedSeconds = 0.0f;
unsigned long lastSampleMs = 0;
unsigned long lastDiscoveryBroadcastMs = 0;
String parsedTokens[kMaxSplitTokens];
int parsedTokenCount = 0;
String receivedMessage;
const String kUdpAckResponse = "Acknowledged";
UdpSubscriber subscribers[kMaxSubscribers];
float accelXOffsetG = 0.0f;
float accelYOffsetG = 0.0f;
float accelZOffsetG = 0.0f;

String readUdpPacketString(int packetSize) {
    if (packetSize <= 0) {
        return "";
    }

    const size_t bytesToRead =
        static_cast<size_t>(packetSize > static_cast<int>(kMaxUdpPacketBytes)
                                ? kMaxUdpPacketBytes
                                : packetSize);
    char buffer[kMaxUdpPacketBytes + 1];
    const int bytesRead = udp.read(buffer, bytesToRead);
    if (bytesRead <= 0) {
        return "";
    }

    buffer[bytesRead] = '\0';
    String payload = String(buffer);
    payload.trim();  // Normalize CRLF/whitespace differences across clients.
    return payload;
}

bool isSubscribeMessage(const String& message) {
    return message == "listen" || message == "subscribe" ||
           message.startsWith("listen:") || message.startsWith("subscribe:");
}

bool isDiscoveryMessage(const String& message) {
    return message == "discover" || message.startsWith("discover:");
}

void showMatrixText(const char* text) {
    matrix.beginDraw();
    matrix.stroke(0xFFFFFFFF);
    matrix.textScrollSpeed(70);
    matrix.textFont(Font_5x7);
    matrix.beginText(0, 1, 0xFFFFFFFF);
    matrix.println(text);
    matrix.endText(SCROLL_LEFT);
    matrix.endDraw();
}

void connectToWifi() {
    const unsigned long wifiTimeoutMs = 3000; // 5 seconds timeout for each attempt
    unsigned long startAttemptTime;

    // First, try the hotspot WiFi SSID
    Serial.print("Connecting to ");
    Serial.println(WIFI_SSID_HOTSPOT);

    WiFi.begin(WIFI_SSID_HOTSPOT, WIFI_PASSWORD_HOTSPOT);
    startAttemptTime = millis();
    while (WiFi.status() != WL_CONNECTED && millis() - startAttemptTime < wifiTimeoutMs) {
        delay(100);
        Serial.print(".");
    }

    if (WiFi.status() == WL_CONNECTED) {
        Serial.println("\nConnected to Hotspot");
        delay(500);
        Serial.print("IP address: ");
        Serial.println(WiFi.localIP());
        return;
    }

    // If not connected, try main credentials
    Serial.println("\nFailed to connect to hotspot. Trying main WiFi...");
    WiFi.disconnect();
    delay(500);

    Serial.print("Connecting to ");
    Serial.println(WIFI_SSID);

    WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
    startAttemptTime = millis();
    while (WiFi.status() != WL_CONNECTED && millis() - startAttemptTime < wifiTimeoutMs) {
        delay(100);
        Serial.print(".");
    }

    if (WiFi.status() == WL_CONNECTED) {
        Serial.println("\nConnected to WiFi");
        delay(500);
        Serial.print("IP address: ");
        Serial.println(WiFi.localIP());
        return;
    } else {
        Serial.println("\nFailed to connect to both WiFi networks.");
        // Optionally, could retry, restart, or continue to fail.
    }
}

int subscriberCount() {
    int count = 0;
    for (size_t i = 0; i < kMaxSubscribers; i++) {
        if (subscribers[i].active) {
            count += 1;
        }
    }
    return count;
}

void pruneExpiredSubscribers() {
    const unsigned long nowMs = millis();
    for (size_t i = 0; i < kMaxSubscribers; i++) {
        if (subscribers[i].active &&
            nowMs - subscribers[i].lastSeenMs > kSubscriberTimeoutMs) {
            subscribers[i].active = false;
            Serial.print("Removed inactive listener ");
            Serial.print(subscribers[i].ip);
            Serial.print(":");
            Serial.println(subscribers[i].port);
        }
    }
}

uint16_t parseListenerPort(const String& message, uint16_t fallbackPort) {
    int separatorIndex = message.indexOf(':');
    if (separatorIndex < 0) {
        return fallbackPort;
    }

    const String command = message.substring(0, separatorIndex);
    if (command != "listen" && command != "subscribe" && command != "discover") {
        return fallbackPort;
    }

    int endIndex = message.indexOf(',', separatorIndex + 1);
    if (endIndex < 0) {
        endIndex = message.length();
    }

    const long requestedPort = message.substring(separatorIndex + 1, endIndex).toInt();
    if (requestedPort <= 0 || requestedPort > 65535) {
        return fallbackPort;
    }

    return static_cast<uint16_t>(requestedPort);
}

void registerSubscriber(IPAddress ip, uint16_t port) {
    pruneExpiredSubscribers();

    int freeIndex = -1;
    int oldestIndex = 0;
    unsigned long oldestSeenMs = 0xFFFFFFFFUL;

    for (size_t i = 0; i < kMaxSubscribers; i++) {
        if (subscribers[i].active &&
            subscribers[i].ip == ip &&
            subscribers[i].port == port) {
            subscribers[i].lastSeenMs = millis();
            return;
        }

        if (!subscribers[i].active && freeIndex < 0) {
            freeIndex = static_cast<int>(i);
        }

        if (subscribers[i].lastSeenMs < oldestSeenMs) {
            oldestSeenMs = subscribers[i].lastSeenMs;
            oldestIndex = static_cast<int>(i);
        }
    }

    const int targetIndex = freeIndex >= 0 ? freeIndex : oldestIndex;
    subscribers[targetIndex].ip = ip;
    subscribers[targetIndex].port = port;
    subscribers[targetIndex].lastSeenMs = millis();
    subscribers[targetIndex].active = true;

    Serial.print("Registered listener ");
    Serial.print(ip);
    Serial.print(":");
    Serial.print(port);
    Serial.print(" (");
    Serial.print(subscriberCount());
    Serial.println(" total)");
}

IPAddress computeBroadcastAddress() {
    const IPAddress ip = WiFi.localIP();
    const IPAddress subnet = WiFi.subnetMask();
    IPAddress broadcast;
    for (int i = 0; i < 4; i++) {
        broadcast[i] = ip[i] | static_cast<uint8_t>(~subnet[i]);
    }
    return broadcast;
}

void sendDiscoveryBroadcast() {
    if (WiFi.status() != WL_CONNECTED) {
        return;
    }

    const String discoveryPayload = "arduino:ip:" + WiFi.localIP().toString() +
                                    ",port:" + String(kUdpPort) +
                                    ",listeners:" + String(subscriberCount());
    const IPAddress broadcastIp = computeBroadcastAddress();
    udp.beginPacket(broadcastIp, kUdpPort);
    udp.print(discoveryPayload);
    udp.endPacket();
}

void sendUdpMessage(const String& message) {
    pruneExpiredSubscribers();

    for (size_t i = 0; i < kMaxSubscribers; i++) {
        if (!subscribers[i].active) {
            continue;
        }

        udp.beginPacket(subscribers[i].ip, subscribers[i].port);
        udp.print(message);
        udp.endPacket();
    }
}

void splitString(String& str) {
    parsedTokenCount = 0;
    int startIndex = 0;
    const int stringLength = str.length();

    for (int i = 0; i < stringLength; i++) {
        const char c = str[i];
        if (c == ':' || c == ',' || c == '\n') {
            if (parsedTokenCount < static_cast<int>(kMaxSplitTokens)) {
                parsedTokens[parsedTokenCount] = str.substring(startIndex, i);
                Serial.println(parsedTokens[parsedTokenCount]);
                parsedTokenCount += 1;
            }
            startIndex = i + 1;
        }
    }

    if (startIndex < stringLength && parsedTokenCount < static_cast<int>(kMaxSplitTokens)) {
        parsedTokens[parsedTokenCount] = str.substring(startIndex, stringLength);
        Serial.println(parsedTokens[parsedTokenCount]);
        parsedTokenCount += 1;
    }
}

void parseCommand(String& command) {
    if (command == "red") {
        // Reserved for future command handling.
    } else if (command == "blue") {
        // Reserved for future command handling.
    }

    if (command == "hi") {
        // Reserved for future command handling.
    }
}

void initializeMpu() {
    if (!mpu.begin()) {
        Serial.println("Failed to find MPU6050 chip");
        while (true) {
            delay(10000);
        }
    }

    mpu.setAccelerometerRange(MPU6050_RANGE_2_G);
    mpu.setFilterBandwidth(MPU6050_BAND_21_HZ);
    Serial.println("MPU6050 initialized");
}

void calibrateAccelOffsets() {
    Serial.println("Calibrating accelerometer offsets (keep device still)...");
    showMatrixText("KEEP STILL");
    float xSumG = 0.0f;
    float ySumG = 0.0f;
    float zSumG = 0.0f;

    for (int i = 0; i < kCalibrationSamples; i++) {
        sensors_event_t accelEvent, gyroEvent, tempEvent;
        mpu.getEvent(&accelEvent, &gyroEvent, &tempEvent);
        xSumG += accelEvent.acceleration.x / 9.81f;
        ySumG += accelEvent.acceleration.y / 9.81f;
        zSumG += accelEvent.acceleration.z / 9.81f;
        delay(kCalibrationDelayMs);
    }

    accelXOffsetG = xSumG / kCalibrationSamples;
    accelYOffsetG = ySumG / kCalibrationSamples;
    accelZOffsetG = zSumG / kCalibrationSamples;

    Serial.print("Accel offset X (g): ");
    Serial.println(accelXOffsetG, 4);
    Serial.print("Accel offset Y (g): ");
    Serial.println(accelYOffsetG, 4);
    Serial.print("Accel offset Z (g): ");
    Serial.println(accelZOffsetG, 4);
    showMatrixText("READY");
}

void setup() {
    Serial.begin(115200);
    matrix.begin();
    showMatrixText("BOOT");

    connectToWifi();
    udp.begin(kUdpPort);
    Serial.print("UDP started on port ");
    Serial.println(kUdpPort);
    sendDiscoveryBroadcast();
    lastDiscoveryBroadcastMs = millis();

    initializeMpu();
    calibrateAccelOffsets();
}

void loop() {
    const int packetSize = udp.parsePacket();
    if (packetSize > 0) {
        receivedMessage = readUdpPacketString(packetSize);
        if (receivedMessage.length() == 0) {
            Serial.println("Ignored empty UDP packet");
            return;
        }

        Serial.println("Received: " + receivedMessage);

        if (isDiscoveryMessage(receivedMessage)) {
            const String discoveryResponse = "arduino:ip:" + WiFi.localIP().toString() +
                                             ",port:" + String(kUdpPort) +
                                             ",listeners:" + String(subscriberCount());
            udp.beginPacket(udp.remoteIP(), udp.remotePort());
            udp.print(discoveryResponse);
            udp.endPacket();
            Serial.println("Sent discovery response: " + discoveryResponse);
            return;
        }

        uint16_t listenerPort = udp.remotePort();
        if (isSubscribeMessage(receivedMessage)) {
            listenerPort = parseListenerPort(receivedMessage, udp.remotePort());
            registerSubscriber(
                udp.remoteIP(),
                listenerPort
            );
        }

        splitString(receivedMessage);
        for (int i = 0; i < parsedTokenCount; i++) {
            parseCommand(parsedTokens[i]);
        }

        if (isSubscribeMessage(receivedMessage)) {
            udp.beginPacket(udp.remoteIP(), listenerPort);
            udp.print(kUdpAckResponse + String(":listeners:") + String(subscriberCount()));
            udp.endPacket();
        }
    }

    const unsigned long nowMs = millis();
    if (nowMs - lastDiscoveryBroadcastMs >= kDiscoveryBroadcastIntervalMs) {
        sendDiscoveryBroadcast();
        lastDiscoveryBroadcastMs = nowMs;
    }

    if (nowMs - lastSampleMs >= kSampleIntervalMs) {
        sensors_event_t accelEvent, gyroEvent, tempEvent;
        mpu.getEvent(&accelEvent, &gyroEvent, &tempEvent);

        // Remove per-axis sensor bias while keeping the signed acceleration.
        const float accelXCorrectedG = (accelEvent.acceleration.x / 9.81f) - accelXOffsetG;
        const float accelYCorrectedG = (accelEvent.acceleration.y / 9.81f) - accelYOffsetG;
        const float accelZCorrectedG = (accelEvent.acceleration.z / 9.81f) - accelZOffsetG;

        String message = "t:" + String(elapsedSeconds, 2) +
                         ",ax:" + String(accelXCorrectedG, 3) +
                         ",ay:" + String(accelYCorrectedG, 3) +
                         ",az:" + String(accelZCorrectedG, 3);
        sendUdpMessage(message);

        Serial.println("Sent: " + message);
        elapsedSeconds += (kSampleIntervalMs / 1000.0f);
        lastSampleMs = nowMs;
    }
}
