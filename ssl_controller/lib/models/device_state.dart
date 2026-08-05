class DeviceState {
  bool isConnected;
  bool isAuthenticated;
  bool isArmed;
  bool alarmTriggered;
  String statusMessage;
  String lastResponse;

  DeviceState({
    this.isConnected = false,
    this.isAuthenticated = false,
    this.isArmed = false,
    this.alarmTriggered = false,
    this.statusMessage = 'Disconnected',
    this.lastResponse = '',
  });
}
