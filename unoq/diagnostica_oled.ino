// Diagnostica OLED SSD1306 sulla UNO Q (Qwiic = Wire1).
// Ripete ogni 5 secondi: scansione I2C, inizializzazione dell'OLED, schermo tutto
// acceso per 2 s, poi una scacchiera. Scrive l'esito nella console di App Lab.
// Libreria: solo Arduino_RouterBridge (per la console).
#include <Arduino_RouterBridge.h>
#include <Wire.h>

uint8_t indirizzoOled = 0;
int giro = 0;

int scrivi(uint8_t ind, uint8_t tipo, const uint8_t* dati, int n) {   // 0 = ok
  Wire1.beginTransmission(ind);
  Wire1.write(tipo);
  for (int i = 0; i < n; i++) Wire1.write(dati[i]);
  return Wire1.endTransmission();
}
int comando(uint8_t c) { return scrivi(indirizzoOled, 0x00, &c, 1); }

void scansione(TwoWire& bus, const char* nome) {
  Monitor.print("  "); Monitor.print(nome); Monitor.print(": ");
  int trovati = 0;
  for (uint8_t a = 1; a < 127; a++) {
    bus.beginTransmission(a);
    if (bus.endTransmission() == 0) {
      Monitor.print("0x"); if (a < 16) Monitor.print("0"); Monitor.print(a, HEX);
      if (a == 0x36) Monitor.print(" (Modulino Pixels)");
      if (a == 0x3C || a == 0x3D) Monitor.print(" (OLED)");
      Monitor.print("  ");
      trovati++;
      if (&bus == &Wire1 && (a == 0x3C || a == 0x3D)) indirizzoOled = a;
    }
  }
  if (!trovati) Monitor.print("nessun dispositivo");
  Monitor.println("");
}

int inizializza() {
  const uint8_t init[] = {
    0xAE, 0xD5, 0x80, 0xA8, 0x3F, 0xD3, 0x00, 0x40,
    0x8D, 0x14,                       // pompa di carica: senza, il pannello resta nero
    0x20, 0x00, 0xA1, 0xC8, 0xDA, 0x12, 0x81, 0xCF,
    0xD9, 0xF1, 0xDB, 0x40, 0xA6, 0x2E, 0xAF };
  int err = 0;
  for (uint8_t c : init) if (comando(c)) err++;
  return err;
}

int scacchiera() {
  int err = 0;
  comando(0x21); comando(0); comando(127);
  comando(0x22); comando(0); comando(7);
  uint8_t blocco[16];
  for (int i = 0; i < 1024; i += 16) {
    for (int k = 0; k < 16; k++) blocco[k] = ((i + k) / 8 % 2) ? 0xF0 : 0x0F;
    if (scrivi(indirizzoOled, 0x40, blocco, 16)) err++;
  }
  return err;
}

void setup() {
  Bridge.begin();
  Monitor.begin();
  Wire.begin();
  Wire1.begin();
  delay(1000);
}

void loop() {
  giro++;
  Monitor.print("\n=== diagnostica OLED, giro "); Monitor.println(giro);
  indirizzoOled = 0;
  scansione(Wire1, "Wire1 (Qwiic)");
  scansione(Wire, "Wire (pin A4/A5)");

  if (!indirizzoOled) {
    Monitor.println("ESITO A: OLED NON TROVATO sul Qwiic. Il chip non risponde: fili SDA/SCL, VCC/GND o OLED guasto.");
  } else {
    int e1 = inizializza();
    int e2 = comando(0xA5);           // tutto acceso, ignora la memoria
    delay(2000);
    comando(0xA4);                    // torna a mostrare la memoria
    int e3 = scacchiera();
    Monitor.print("  inizializzazione: errori "); Monitor.print(e1 + e2);
    Monitor.print(", scrittura scacchiera: errori "); Monitor.println(e3);
    if (e1 + e2 + e3 == 0)
      Monitor.println("ESITO B: OLED trovato e comandi accettati. Lo schermo DEVE accendersi (2 s bianco, poi scacchiera). Se resta nero: pannello guasto o VCC insufficiente.");
    else
      Monitor.println("ESITO C: OLED trovato ma alcuni invii falliscono: contatto che va e viene sui fili o sul connettore.");
  }
  delay(3000);
}
