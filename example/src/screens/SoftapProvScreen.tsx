import { useCallback, memo, useState, type ReactNode } from 'react';
import {
  AppState,
  Linking,
  Platform,
  View,
  Text,
  ActivityIndicator,
  Alert,
  StyleSheet,
  TouchableOpacity,
  FlatList,
  TextInput,
  ScrollView,
} from 'react-native';
import {
  useSoftapProvisioning,
  PTJoinStatus,
  PTSecurity,
  type JoinFallback,
  type PTWifiEntry,
  type PTException,
} from 'react-native-esp-prov-toolkit';
import { useNavigation } from '@react-navigation/native';
import Icon from 'react-native-vector-icons/Ionicons';

const DEVICE_PREFIX = 'REACT_';
// Wi-Fi auth mode 0 is an open network: it has no password.
const AUTH_OPEN = 0;

// Android opens its Wi-Fi page. iOS has no public link to the Wi-Fi page ("App-Prefs:" is
// private API): openSettings() opens this app's page in Settings, one step from Wi-Fi.
const openWifiSettings = () => {
  if (Platform.OS === 'android') {
    Linking.sendIntent('android.settings.WIFI_SETTINGS').catch(() => Linking.openSettings());
  } else {
    Linking.openSettings();
  }
};

// Without location the Wi-Fi name can't be read, so the walk-through can't see the device's
// network when the user joins it in Settings.
// Settles once the user is done with the alert, so the walk-through asks the system to join only
// then: its dialog would otherwise cover this one.
const alertForLocationPermission = () =>
  new Promise<void>(resolve => {
    // Settings: done once the user is back in the app.
    const openSettings = () => {
      const subscription = AppState.addEventListener('change', next => {
        if (next === 'active') {
          subscription.remove();
          resolve();
        }
      });
      Linking.openSettings().catch(() => {
        subscription.remove();
        resolve();
      });
    };
    Alert.alert(
      'Location Permission',
      'This app needs location to see which Wi-Fi network the phone is on.',
      [
        { text: 'Settings', onPress: openSettings },
        { text: 'OK', style: 'default', onPress: () => resolve() },
      ],
      // Android: tapping outside or Back closes the alert; that counts as done too.
      { cancelable: true, onDismiss: () => resolve() }
    );
  });

interface WifiItemProps {
  wifi: PTWifiEntry;
  onPress: (wifi: PTWifiEntry) => void;
}

const WifiItem = memo(({ wifi, onPress }: WifiItemProps) => (
  <TouchableOpacity style={styles.wifiItem} onPress={() => onPress(wifi)}>
    <View style={styles.wifiHeader}>
      <Text style={styles.wifiSSID}>{wifi.ssid}</Text>
      <Text style={styles.wifiRSSI}>{wifi.rssi} dBm</Text>
    </View>
    <View style={styles.wifiDetails}>
      <Text style={styles.wifiDetail}>Channel: {wifi.channel}</Text>
      <Text style={styles.wifiDetail}>Auth: {wifi.auth}</Text>
    </View>
  </TouchableOpacity>
));

interface WifiListProps {
  wifiList: PTWifiEntry[];
  onWifiSelect: (wifi: PTWifiEntry) => void;
}

function WifiList({ wifiList, onWifiSelect }: WifiListProps) {
  const renderItem = useCallback(
    ({ item }: { item: PTWifiEntry }) => <WifiItem wifi={item} onPress={onWifiSelect} />,
    [onWifiSelect]
  );

  // One network can be listed once per access point, so the SSID alone repeats.
  const keyExtractor = useCallback(
    (item: PTWifiEntry, index: number) => `${item.ssid}|${item.bssid ?? ''}|${index}`,
    []
  );

  return (
    <FlatList
      data={wifiList}
      renderItem={renderItem}
      keyExtractor={keyExtractor}
      style={styles.wifiList}
      contentContainerStyle={styles.wifiListContent}
      showsVerticalScrollIndicator={false}
      ListEmptyComponent={<Text style={styles.subtitle}>The device sees no networks.</Text>}
    />
  );
}

interface ButtonProps {
  title: string;
  onPress: () => void;
  kind?: 'primary' | 'secondary' | 'success' | 'error';
  disabled?: boolean;
}

function Button({ title, onPress, kind = 'primary', disabled = false }: ButtonProps) {
  return (
    <TouchableOpacity
      style={[styles.button, styles[kind], disabled && styles.disabledButton]}
      onPress={onPress}
      disabled={disabled}
    >
      <Text style={[styles.buttonText, kind === 'secondary' && styles.secondaryText]}>{title}</Text>
    </TouchableOpacity>
  );
}

interface StepViewProps {
  icon?: { name: string; color: string };
  title: string;
  subtitle?: string;
  children?: ReactNode;
}

// One step of the walk-through: an icon, or a spinner when there is none, and its text.
function StepView({ icon, title, subtitle, children }: StepViewProps) {
  return (
    // Scrolls, so a long error never pushes the title and its code off the screen.
    <ScrollView contentContainerStyle={styles.stepContent}>
      {icon ? (
        <Icon name={icon.name} size={64} color={icon.color} style={styles.icon} />
      ) : (
        <ActivityIndicator size="large" color="#007AFF" style={styles.icon} />
      )}
      <Text style={styles.title}>{title}</Text>
      {subtitle !== undefined && <Text style={styles.subtitle}>{subtitle}</Text>}
      {children}
    </ScrollView>
  );
}

interface PasswordStepProps {
  network: PTWifiEntry;
  onBack: () => void;
  onSend: (password: string) => void;
}

// The password lives only in this step: it is cleared on send, and gone when the step goes.
function PasswordStep({ network, onBack, onSend }: PasswordStepProps) {
  const [password, setPassword] = useState('');
  const isOpen = network.auth === AUTH_OPEN;
  const canSend = isOpen || password !== '';
  const send = () => {
    onSend(password);
    setPassword('');
  };
  return (
    <StepView
      icon={{ name: 'lock-closed', color: '#007AFF' }}
      title="Enter WiFi Password"
      subtitle={
        isOpen
          ? `${network.ssid} is an open network.`
          : `Please enter the password for ${network.ssid}`
      }
    >
      {!isOpen && (
        <TextInput
          style={styles.input}
          placeholder="WiFi Password"
          secureTextEntry
          value={password}
          onChangeText={setPassword}
          autoCapitalize="none"
          autoCorrect={false}
          returnKeyType="send"
          onSubmitEditing={canSend ? send : undefined}
        />
      )}
      <Button title="Provision Device" onPress={send} disabled={!canSend} />
      <Button title="Back" kind="secondary" onPress={onBack} />
    </StepView>
  );
}

// NEHotspotConfigurationError codes, as Apple's NetworkExtension header names them.
const IOS_JOIN_ERRORS: Record<number, string> = {
  0: 'invalid',
  1: 'invalid SSID',
  2: 'invalid WPA passphrase',
  3: 'invalid WEP passphrase',
  4: 'invalid EAP settings',
  5: 'invalid Hotspot 2.0 settings',
  6: 'invalid Hotspot 2.0 domain name',
  7: 'user denied',
  8: 'internal',
  9: 'pending',
  10: 'system configuration',
  11: 'unknown',
  12: 'join once not supported',
  13: 'already associated',
  14: 'app not in foreground',
  15: 'invalid SSID prefix',
  16: 'user unauthorized',
  17: 'system denied',
};

// Why the system's join didn't get the phone onto the device's network.
function fallbackText(why: JoinFallback): string | undefined {
  switch (why.kind) {
    case 'not-asked':
      return undefined;
    case 'no-answer':
      return 'The system gave no answer in time.';
    case 'error':
      return `The join failed: ${errorText(why.error)}`;
    case 'answered': {
      const { status, name, systemCode } = why.result;
      const meaning = systemCode !== undefined ? IOS_JOIN_ERRORS[systemCode] : undefined;
      const code =
        systemCode !== undefined
          ? `, system code ${systemCode}${meaning !== undefined ? ` (${meaning})` : ''}`
          : '';
      const joined = name !== undefined ? ` (${name})` : '';
      return `The system answered ${PTJoinStatus[status]}${joined}${code}.`;
    }
  }
}

function errorText(error: PTException): string {
  // The OS's own code and message say why, for example -1004 "could not connect" on iOS.
  const native = [
    error.systemCode !== undefined ? `system code ${error.systemCode}` : '',
    error.nativeMessage ?? '',
  ].filter(part => part !== '');
  return (
    `${error.description} (code ${error.code})` + (native.length ? `\n${native.join('\n')}` : '')
  );
}

export function SoftapProvScreen() {
  const navigation = useNavigation();
  const { state, currentNetwork, start, chooseNetwork, sendPassword, cancel } =
    useSoftapProvisioning({
      devicePrefix: DEVICE_PREFIX,
      security: PTSecurity.SECURITY_0,
      onLocationDenied: alertForLocationPermission,
    });

  const isDeviceNetwork = currentNetwork?.startsWith(DEVICE_PREFIX) ?? false;
  const goBack = () => navigation.goBack();
  // Leaving the screen alone would stop the walk-through too; cancel says so out loud.
  const cancelAndGoBack = () => {
    cancel();
    navigation.goBack();
  };
  const cancelButton = <Button title="Cancel" kind="secondary" onPress={cancelAndGoBack} />;

  const renderStep = () => {
    switch (state.step) {
      case 'idle':
        return (
          <StepView icon={{ name: 'wifi', color: '#007AFF' }} title="SoftAP Provisioning">
            <Button title="Start" onPress={start} />
          </StepView>
        );
      case 'starting':
        return <StepView title="Checking the current network…">{cancelButton}</StepView>;
      case 'askingSystem':
        return (
          <StepView
            title="Looking for your device…"
            subtitle={`Answer the system's prompt to join the device's network ("${DEVICE_PREFIX}…").`}
          >
            {cancelButton}
          </StepView>
        );
      case 'joinByHand':
        return (
          <StepView
            icon={{ name: 'wifi', color: '#007AFF' }}
            title="Connect to Device"
            subtitle={
              (Platform.OS === 'ios'
                ? `In Settings, open Wi-Fi and join the network that starts with "${DEVICE_PREFIX}", then come back.`
                : `Join the network that starts with "${DEVICE_PREFIX}" in your phone's Wi-Fi settings, then come back.`) +
              (fallbackText(state.why) !== undefined ? `\n\n${fallbackText(state.why)}` : '')
            }
          >
            <Button title="Open WiFi Settings" onPress={openWifiSettings} />
            {state.canAskSystem && <Button title="Try again" kind="secondary" onPress={start} />}
            {cancelButton}
          </StepView>
        );
      case 'connecting':
        return (
          <StepView title="Establishing Connection" subtitle={`Connecting to ${state.deviceName}…`}>
            {cancelButton}
          </StepView>
        );
      case 'choosingNetwork':
        if (state.chosen !== undefined) {
          return (
            <PasswordStep
              network={state.chosen}
              onBack={() => chooseNetwork(undefined)}
              onSend={sendPassword}
            />
          );
        }
        return (
          <View style={styles.content}>
            <Text style={styles.title}>Connected to {state.deviceName}</Text>
            <Text style={styles.subtitle}>Select a WiFi network to provision</Text>
            <WifiList wifiList={state.networks} onWifiSelect={chooseNetwork} />
            {cancelButton}
          </View>
        );
      case 'provisioning':
        return (
          <StepView title="Provisioning Device" subtitle={`Sending ${state.ssid} to the device…`} />
        );
      case 'success':
        return (
          <StepView
            icon={{ name: 'checkmark-circle', color: '#00C851' }}
            title="Provisioning Successful!"
            subtitle={`${state.deviceName} has been configured.`}
          >
            <Button title="Back" kind="success" onPress={goBack} />
          </StepView>
        );
      case 'failure':
        return (
          <StepView
            icon={{ name: 'alert-circle', color: '#FF3B30' }}
            title="Provisioning Failed"
            subtitle={errorText(state.error)}
          >
            <Button title="Try again" kind="error" onPress={start} />
            <Button title="Back" kind="secondary" onPress={goBack} />
          </StepView>
        );
    }
  };

  return (
    <View style={styles.screen}>
      <View style={styles.ssidBanner}>
        <Text style={styles.ssidLabel}>Current Network</Text>
        <Text style={[styles.ssidValue, isDeviceNetwork && styles.ssidValueMatched]}>
          {currentNetwork ?? 'Unknown'}
        </Text>
      </View>
      {renderStep()}
    </View>
  );
}

const styles = StyleSheet.create({
  screen: {
    flex: 1,
    backgroundColor: '#fff',
  },
  ssidBanner: {
    paddingVertical: 12,
    paddingHorizontal: 16,
    backgroundColor: '#f5f5f5',
    borderBottomWidth: 1,
    borderBottomColor: '#e0e0e0',
  },
  ssidLabel: {
    fontSize: 12,
    color: '#888',
    marginBottom: 4,
  },
  ssidValue: {
    fontSize: 16,
    fontWeight: '600',
    color: '#333',
  },
  ssidValueMatched: {
    color: '#00C851',
  },
  stepContent: {
    flexGrow: 1,
    padding: 24,
    alignItems: 'center',
    justifyContent: 'center',
  },
  content: {
    flex: 1,
    padding: 24,
    alignItems: 'center',
    justifyContent: 'center',
  },
  icon: {
    marginBottom: 24,
  },
  title: {
    fontSize: 24,
    fontWeight: 'bold',
    color: '#333',
    textAlign: 'center',
    marginBottom: 12,
  },
  subtitle: {
    // Full width, so every line wraps inside the screen instead of running off its edge.
    alignSelf: 'stretch',
    fontSize: 16,
    color: '#666',
    textAlign: 'center',
    marginBottom: 24,
  },
  button: {
    padding: 16,
    borderRadius: 8,
    width: '100%',
    maxWidth: 300,
    alignItems: 'center',
    marginTop: 12,
  },
  primary: {
    backgroundColor: '#007AFF',
  },
  secondary: {
    backgroundColor: 'transparent',
    borderWidth: 1,
    borderColor: '#007AFF',
  },
  error: {
    backgroundColor: '#FF3B30',
  },
  success: {
    backgroundColor: '#00C851',
  },
  disabledButton: {
    backgroundColor: '#CCCCCC',
    borderColor: '#CCCCCC',
  },
  buttonText: {
    color: 'white',
    fontSize: 16,
    fontWeight: '600',
  },
  secondaryText: {
    color: '#007AFF',
  },
  input: {
    width: '100%',
    maxWidth: 300,
    height: 50,
    borderWidth: 1,
    borderColor: '#CCCCCC',
    borderRadius: 8,
    paddingHorizontal: 16,
    marginBottom: 12,
    fontSize: 16,
  },
  wifiList: {
    width: '100%',
    marginTop: 16,
  },
  wifiListContent: {
    paddingBottom: 16,
  },
  wifiItem: {
    backgroundColor: '#f8f8f8',
    borderRadius: 8,
    padding: 16,
    marginBottom: 8,
  },
  wifiHeader: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginBottom: 8,
  },
  wifiSSID: {
    fontSize: 16,
    fontWeight: '600',
    color: '#333',
  },
  wifiRSSI: {
    fontSize: 14,
    color: '#666',
  },
  wifiDetails: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 8,
  },
  wifiDetail: {
    fontSize: 14,
    color: '#666',
  },
});
