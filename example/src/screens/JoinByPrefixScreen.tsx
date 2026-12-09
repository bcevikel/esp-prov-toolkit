import { useState } from 'react';
import { View, Text, StyleSheet, ScrollView, TouchableOpacity, TextInput } from 'react-native';
import {
  isJoinByPrefixSupported,
  joinNetworkByPrefix,
  leaveNetworkByPrefix,
  PTJoinStatus,
  type PTJoinResult,
} from 'react-native-esp-prov-toolkit';

function describe(result: PTJoinResult): string {
  const parts = [PTJoinStatus[result.status]];
  if (result.name !== undefined) parts.push(`name: ${result.name}`);
  if (result.systemCode !== undefined) parts.push(`system code: ${result.systemCode}`);
  return parts.join(', ');
}

function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export function JoinByPrefixScreen() {
  const [prefix, setPrefix] = useState('PROV_');
  const [supported] = useState(() => isJoinByPrefixSupported());
  const [answer, setAnswer] = useState('No join yet.');

  const onJoin = async () => {
    setAnswer('Asking the system…');
    try {
      setAnswer(describe(await joinNetworkByPrefix(prefix)));
    } catch (error) {
      setAnswer(messageOf(error));
    }
  };

  const onLeave = async () => {
    try {
      await leaveNetworkByPrefix(prefix);
      setAnswer('Left.');
    } catch (error) {
      setAnswer(messageOf(error));
    }
  };

  return (
    <ScrollView style={styles.container}>
      <View style={styles.section}>
        <Text style={styles.sectionTitle}>Join by prefix</Text>
        <Text style={styles.statusText}>
          {supported ? 'Supported on this phone.' : 'Not supported on this phone.'}
        </Text>
        <TextInput
          style={styles.input}
          value={prefix}
          onChangeText={setPrefix}
          autoCapitalize="none"
          autoCorrect={false}
          placeholder="Network name prefix"
        />
        <Text style={styles.statusText}>{answer}</Text>
        <TouchableOpacity style={styles.button} onPress={onJoin}>
          <Text style={styles.buttonText}>Join</Text>
        </TouchableOpacity>
        <TouchableOpacity style={[styles.button, styles.secondButton]} onPress={onLeave}>
          <Text style={styles.buttonText}>Leave</Text>
        </TouchableOpacity>
      </View>
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
    backgroundColor: '#fff',
  },
  section: {
    padding: 16,
  },
  sectionTitle: {
    fontSize: 20,
    fontWeight: 'bold',
    marginBottom: 16,
    color: '#333',
  },
  statusText: {
    fontSize: 16,
    marginBottom: 16,
    color: '#666',
  },
  button: {
    backgroundColor: '#007AFF',
    padding: 16,
    borderRadius: 8,
    alignItems: 'center',
  },
  secondButton: {
    marginTop: 12,
  },
  buttonText: {
    color: 'white',
    fontSize: 16,
    fontWeight: '600',
  },
  input: {
    borderWidth: 1,
    borderColor: '#ddd',
    borderRadius: 8,
    padding: 12,
    marginBottom: 16,
    fontSize: 16,
  },
});
