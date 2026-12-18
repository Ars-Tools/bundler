import ArgumentParser

private func invokeStoreMain() async {
    await StoreCLI.main(nil)
}

await invokeStoreMain()
