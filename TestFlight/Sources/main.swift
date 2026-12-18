import ArgumentParser

private func invokeTestFlightMain() async {
    await TestFlightCLI.main(nil)
}

await invokeTestFlightMain()
