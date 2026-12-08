
#include <Arduino.h>
#include <Servo.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

constexpr uint8_t SERVO_PIN = 10;
constexpr uint8_t SOLENOID_PIN = 5;
constexpr uint8_t VALVE_PIN = 2;
constexpr unsigned long BAUD_RATE = 9600;
constexpr unsigned long MAX_VALVE_DURATION_US = 4000000000UL; // 4000 seconds

// Solenoid settings
constexpr float MAX_FREQUENCY_HZ = 100.0f;
constexpr float DUTY_CYCLE = 0.5f;

// Servo settings
constexpr unsigned long SERVO_UPDATE_US = 20000UL; // 50 Hz

Servo dropServo;

// Servo movement state
float currentAngle = 0.0f;
float targetAngle = 0.0f;
float servoSpeed = 0.0f;   // Degrees per second
bool servoMoving = false;

unsigned long lastServoUpdateUs = 0;

// Shake state
bool shaking = false;
bool solenoidOn = false;

unsigned long shakeStartUs = 0;
unsigned long shakeDurationUs = 0;
unsigned long halfPeriodUs = 0;
unsigned long lastToggleUs = 0;

// Valve pulse state
bool valveOn = false;
unsigned long valveStartUs = 0;
unsigned long valveDurationUs = 0;

// Serial input
char commandBuffer[64];
uint8_t commandLength = 0;

// --------------------------------------------------
// Servo control
// --------------------------------------------------

void setServoTarget(float angle, float speed = 0.0f) {

  targetAngle = angle;

  // Immediate movement if no speed is supplied
  if (speed <= 0.0f) {
    servoMoving = false;
    currentAngle = targetAngle;
    dropServo.write((int)roundf(currentAngle));

    Serial.print("OK: Servo angle ");
    Serial.println(currentAngle, 2);
    return;
  }

  servoSpeed = speed;
  servoMoving = true;
  lastServoUpdateUs = micros();

  Serial.print("OK: Servo moving to ");
  Serial.print(targetAngle, 2);
  Serial.print(" deg at ");
  Serial.print(servoSpeed, 2);
  Serial.println(" deg/s");
}

void updateServo() {

  if (!servoMoving) return;

  unsigned long now = micros();
  unsigned long elapsedUs = now - lastServoUpdateUs;

  if (elapsedUs < SERVO_UPDATE_US) return;

  lastServoUpdateUs = now;

  // Maximum angular movement during elapsed time
  float deltaAngle =
      servoSpeed * ((float)elapsedUs / 1000000.0f);

  float remaining = targetAngle - currentAngle;

  if (fabs(remaining) <= deltaAngle) {

    currentAngle = targetAngle;
    servoMoving = false;

    dropServo.write((int)roundf(currentAngle));

    Serial.print("OK: Servo reached ");
    Serial.println(currentAngle, 2);

  } else {

    if (remaining > 0.0f) {
      currentAngle += deltaAngle;
    } else {
      currentAngle -= deltaAngle;
    }

    dropServo.write((int)roundf(currentAngle));
  }
}

// --------------------------------------------------
// Solenoid control
// --------------------------------------------------

void stopShake() {
  shaking = false;
  solenoidOn = false;
  digitalWrite(SOLENOID_PIN, LOW);
}

void beginShake(float frequency, unsigned long durationUs,
                unsigned long startUs) {
  stopShake();

  halfPeriodUs = (unsigned long)(500000.0f / frequency);
  shakeDurationUs = durationUs;

  shakeStartUs = startUs;
  lastToggleUs = startUs;

  shaking = true;
  solenoidOn = true;

  digitalWrite(SOLENOID_PIN, HIGH);
}

void startShake(float frequency, float duration) {

  if (!isfinite(frequency) || !isfinite(duration) ||
      frequency <= 0.0f ||
      frequency > MAX_FREQUENCY_HZ ||
      duration <= 0.0f ||
      duration > 4000.0f) {

    Serial.println("ERR: Invalid frequency or duration");
    return;
  }

  beginShake(frequency, (unsigned long)(duration * 1000000.0f), micros());

  Serial.print("OK: Shaking at ");
  Serial.print(frequency, 2);
  Serial.print(" Hz for ");
  Serial.print(duration, 2);
  Serial.println(" seconds");
}

bool updateShake(unsigned long now) {

  if (!shaking) return false;

  if ((unsigned long)(now - shakeStartUs) >= shakeDurationUs) {
    stopShake();
    return true;
  }

  if ((unsigned long)(now - lastToggleUs) >= halfPeriodUs) {
    lastToggleUs = now;
    solenoidOn = !solenoidOn;
    digitalWrite(SOLENOID_PIN, solenoidOn ? HIGH : LOW);
  }

  return false;
}

// --------------------------------------------------
// Valve control
// --------------------------------------------------

void stopValve() {
  valveOn = false;
  digitalWrite(VALVE_PIN, LOW);
}

void beginValve(unsigned long durationUs, unsigned long startUs) {
  valveDurationUs = durationUs;
  valveStartUs = startUs;
  valveOn = true;
  digitalWrite(VALVE_PIN, HIGH);
}

bool updateValve(unsigned long now) {
  if (!valveOn) return false;

  if ((unsigned long)(now - valveStartUs) >= valveDurationUs) {
    stopValve();
    return true;
  }

  return false;
}

// Parse a millisecond duration into microseconds for micros()-based timing.
bool parseValveDuration(const char* text, char** end, unsigned long* durationUs) {
  if (*text < '0' || *text > '9') return false;

  double milliseconds = strtod(text, end);
  double microseconds = milliseconds * 1000.0;

  if (!isfinite(milliseconds) || !isfinite(microseconds) ||
      microseconds < 1.0 || microseconds > MAX_VALVE_DURATION_US) {
    return false;
  }

  // Round up so the pulse is never shorter than the requested duration.
  *durationUs = (unsigned long)ceil(microseconds);
  return true;
}

// --------------------------------------------------
// Serial command parser
// --------------------------------------------------

void processCommand(char* command) {

  // ----------------------------
  // DROP COMMAND
  // ----------------------------

  if (strncmp(command, "drop:", 5) == 0) {

    char* angleString = command + 5;
    char* comma = strchr(angleString, ',');

    float speed = 0.0f;

    // Optional speed argument
    if (comma != NULL) {

      *comma = '\0';

      char* endSpeed;
      speed = strtod(comma + 1, &endSpeed);

      if (endSpeed == comma + 1 ||
          *endSpeed != '\0' ||
          !isfinite(speed) ||
          speed <= 0.0f) {

        Serial.println("ERR: Invalid servo speed");
        return;
      }
    }

    char* endAngle;
    float angle = strtod(angleString, &endAngle);

    if (endAngle == angleString ||
        *endAngle != '\0' ||
        !isfinite(angle) ||
        angle < 0.0f ||
        angle > 180.0f) {

      Serial.println("ERR: Angle must be 0-180");
      return;
    }

    setServoTarget(angle, speed);
  }

  // ----------------------------
  // SHAKE COMMAND
  // ----------------------------

  else if (strncmp(command, "shake:", 6) == 0) {

    char* comma = strchr(command + 6, ',');

    if (!comma) {
      Serial.println("ERR: Expected shake:frequency,duration");
      return;
    }

    *comma = '\0';

    char* endFreq;
    char* endDuration;

    float frequency = strtod(command + 6, &endFreq);
    float duration = strtod(comma + 1, &endDuration);

    if (endFreq == command + 6 ||
        *endFreq != '\0' ||
        endDuration == comma + 1 ||
        *endDuration != '\0') {

      Serial.println("ERR: Invalid shake parameters");
      return;
    }

    startShake(frequency, duration);
  }

  // ----------------------------
  // VALVE COMMAND (milliseconds)
  // ----------------------------

  else if (strncmp(command, "valve:", 6) == 0) {
    char* endDuration;
    unsigned long durationUs;

    if (!parseValveDuration(command + 6, &endDuration, &durationUs) ||
        *endDuration != '\0') {
      Serial.println("ERR: Invalid valve duration (milliseconds)");
      return;
    }

    // No serial output here: it could delay a short pulse at 9600 baud.
    beginValve(durationUs, micros());
  }

  // ----------------------------
  // VALSHAKE COMMAND (milliseconds, Hz)
  // ----------------------------

  else if (strncmp(command, "valshake:", 9) == 0) {
    if (command[9] != 'm') {
      Serial.println("ERR: Expected valshake:mXX,fXX");
      return;
    }

    char* endDuration;
    unsigned long durationUs;

    if (!parseValveDuration(command + 10, &endDuration, &durationUs)) {
      Serial.println("ERR: Invalid valshake duration (milliseconds)");
      return;
    }

    float frequency = 30.0f;

    if (*endDuration == ',') {
      if (endDuration[1] != 'f' ||
          endDuration[2] < '0' || endDuration[2] > '9') {
        Serial.println("ERR: Expected valshake:mXX,fXX");
        return;
      }

      char* endFrequency;
      frequency = strtod(endDuration + 2, &endFrequency);

      if (*endFrequency != '\0') {
        Serial.println("ERR: Invalid valshake frequency");
        return;
      }
    } else if (*endDuration != '\0') {
      Serial.println("ERR: Expected valshake:mXX,fXX");
      return;
    }

    if (!isfinite(frequency) || frequency <= 0.0f ||
        frequency > MAX_FREQUENCY_HZ) {
      Serial.println("ERR: Frequency must be > 0 and <= 100 Hz");
      return;
    }

    if ((double)durationUs * frequency < 1000000.0) {
      Serial.println("ERR: Valshake needs at least one full shake period");
      return;
    }

    // Start both outputs from the same clock reading; keep the loop free
    // to stop them promptly, including for short durations.
    unsigned long startUs = micros();
    beginShake(frequency, durationUs, startUs);
    beginValve(durationUs, startUs);
  }

  // ----------------------------
  // STOP COMMAND
  // ----------------------------

  else if (strcmp(command, "stop") == 0) {

    stopShake();
    stopValve();

    // Stop servo at its current commanded angle
    servoMoving = false;
    targetAngle = currentAngle;

    Serial.println("OK: Stopped");
  }

  else {
    Serial.println("ERR: Unknown command");
  }
}

// --------------------------------------------------
// Setup
// --------------------------------------------------

void setup() {

  Serial.begin(BAUD_RATE);

  pinMode(SOLENOID_PIN, OUTPUT);
  digitalWrite(SOLENOID_PIN, LOW);

  pinMode(VALVE_PIN, OUTPUT);
  digitalWrite(VALVE_PIN, LOW);

  dropServo.attach(SERVO_PIN);
  dropServo.write(0);

  currentAngle = 0.0f;
  targetAngle = 0.0f;

  Serial.println("READY");
}

// --------------------------------------------------
// Main loop
// --------------------------------------------------

void loop() {

  // Read newline-terminated serial commands
  while (Serial.available() > 0) {

    char c = Serial.read();

    if (c == '\n' || c == '\r') {

      if (commandLength > 0) {

        commandBuffer[commandLength] = '\0';
        processCommand(commandBuffer);
        commandLength = 0;
      }
    }

    else if (commandLength < sizeof(commandBuffer) - 1) {

      commandBuffer[commandLength++] = c;
    }

    else {

      commandLength = 0;
      Serial.println("ERR: Command too long");
    }
  }

  // Turn off timed outputs before printing completion messages: serial
  // writes can block longer than a short valve pulse.
  unsigned long now = micros();
  bool valveComplete = updateValve(now);
  bool shakeComplete = updateShake(now);

  if (valveComplete) Serial.println("OK: Valve complete");
  if (shakeComplete) Serial.println("OK: Shake complete");

  updateServo();
}
