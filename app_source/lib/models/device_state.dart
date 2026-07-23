class DeviceState {
  bool isConnected;
  bool isArmed;
  bool alarmTriggered;
  String statusMessage;
  String lastAction;

  DeviceState({
    this.isConnected = false,
    this.isArmed = false,
    this.alarmTriggered = false,
    this.statusMessage = 'Disconnected',
    this.lastAction = '',
  });
}