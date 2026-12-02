package com.example.demo

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.fluxvita.saveslot.connector.ConnectorClient
import com.fluxvita.saveslot.connector.ConnectorManifest
import com.fluxvita.saveslot.connector.ConnectorPlatform
import com.fluxvita.saveslot.connector.SaveslotException
import kotlinx.coroutines.launch
import java.time.ZonedDateTime
import java.util.UUID

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme {
                Surface(Modifier.fillMaxSize()) {
                    SyncScreen(manifest())
                }
            }
        }
    }

    /** How the connector describes itself to the user. */
    private fun manifest() =
        ConnectorManifest(
            id = "com.example.demo",
            name = getString(R.string.app_name),
            description = "Records each tap on the Sync button.",
            logo = "https://example.com/logo.png",
            version = "1.0",
            publisher = "Example",
            platforms = listOf(ConnectorPlatform.ANDROID),
            packages = mapOf(ConnectorPlatform.ANDROID to packageName),
        )
}

/** One sync run: its records and its key are kept until it succeeds, so a retry is applied once. */
private class Run(
    val key: String,
    val records: List<DemoRecord>,
)

@Composable
private fun SyncScreen(manifest: ConnectorManifest) {
    // The service's address and a connection credential, entered by hand for now.
    var baseUrl by remember { mutableStateOf("") }
    var credential by remember { mutableStateOf("") }
    var status by remember { mutableStateOf("Enter the service's address and a credential, then sync.") }
    var syncing by remember { mutableStateOf(false) }
    var pending by remember { mutableStateOf<Run?>(null) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    fun sync() {
        val run = pending ?: newRun().also { pending = it }
        scope.launch {
            status =
                try {
                    val sdk = connect(manifest, baseUrl.trim(), credential.trim())
                    sdk.init()
                    val result = sdk.write(run.records, key = run.key)
                    pending = null
                    "Written: ${result.created} created, ${result.replayed} already written, ${result.pending} waiting for you."
                } catch (e: SaveslotException) {
                    "Failed (${e.code}): ${e.message}" + (e.cause?.message?.let { "\n$it" } ?: "")
                } finally {
                    syncing = false
                }
        }
    }

    // Asked for once, then the sync goes on whatever the answer: without it, a local address fails.
    val askLocalNetwork = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { sync() }

    Column(
        Modifier.safeDrawingPadding().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        OutlinedTextField(baseUrl, { baseUrl = it }, Modifier.fillMaxWidth(), label = { Text("Service URL") }, singleLine = true)
        OutlinedTextField(
            credential,
            { credential = it },
            Modifier.fillMaxWidth(),
            label = { Text("Credential") },
            singleLine = true,
            visualTransformation = PasswordVisualTransformation(),
        )
        Button(
            onClick = {
                syncing = true
                status = "Syncing…"
                if (needsLocalNetwork(context)) askLocalNetwork.launch(LOCAL_NETWORK) else sync()
            },
            enabled = !syncing && baseUrl.isNotBlank() && credential.isNotBlank(),
        ) {
            Text("Sync")
        }
        Text(status)
    }
}

/**
 * Since Android 17 an app needs this permission to reach a local address, such as a development
 * service on the local network or on the emulator's host (10.0.2.2). Only debug builds declare it
 * (src/debug/AndroidManifest.xml): a connector that reaches the service over the internet needs
 * nothing of the kind.
 */
private const val LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"

private fun needsLocalNetwork(context: Context): Boolean {
    if (Build.VERSION.SDK_INT < 37) return false
    val declared =
        context.packageManager
            .getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
            .requestedPermissions
            ?.contains(LOCAL_NETWORK) == true
    return declared && context.checkSelfPermission(LOCAL_NETWORK) != PackageManager.PERMISSION_GRANTED
}

/** The SDK, built with these settings: built again when they change. */
private fun connect(
    manifest: ConnectorManifest,
    baseUrl: String,
    credential: String,
): ConnectorClient {
    ConnectorClient.reset()
    return ConnectorClient
        .builder()
        .setManifest(manifest)
        .setBaseUrl(baseUrl)
        .setCredential(credential)
        .setProvider(DemoProvider())
        .build()
}

/** What the connector collected: here, one tap. */
private fun newRun() =
    Run(
        key = UUID.randomUUID().toString(),
        records = listOf(DemoRecord(UUID.randomUUID().toString(), ZonedDateTime.now(), "${Build.MANUFACTURER} ${Build.MODEL}")),
    )
