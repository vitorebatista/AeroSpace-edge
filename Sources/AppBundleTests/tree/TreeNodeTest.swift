@testable import AppBundle
import Testing

@MainActor
@Suite(.serializedGlobally)
struct TreeNodeTest {
    init() { setUpWorkspacesForTests() }

    @Test func testWindowsToRestoreOnTerminationSkipsMacosPopups() {
        let workspace = Workspace.get(byName: name)
        let popup = TestWindow.new(id: 1, parent: macosPopupWindowsContainer)
        defer { popup.unbindFromParent() }
        let tiled = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let floating = TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer)
        let unbound = TestWindow.new(id: 4, parent: workspace.rootTilingContainer)
        unbound.unbindFromParent()

        let windows = windowsToRestoreOnTermination([popup, tiled, floating, unbound])
        #expect(windows == [tiled, floating, unbound])
    }

    @Test func testChildParentCyclicReferenceMemoryLeak() {
        let workspace = Workspace.get(byName: name) // Don't cache root node
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        #expect(window.parent != nil)
        workspace.rootTilingContainer.unbindFromParent()
        #expect(window.parent == nil)
    }

    @Test func testIsEffectivelyEmpty() {
        let workspace = Workspace.get(byName: name)

        #expect(workspace.isEffectivelyEmpty)
        weak let window: TestWindow? = .new(id: 1, parent: workspace.rootTilingContainer)
        #expect(window != nil)
        #expect(!workspace.isEffectivelyEmpty)
        window!.unbindFromParent()
        #expect(workspace.isEffectivelyEmpty)

        // Don't save to local variable
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        #expect(!workspace.isEffectivelyEmpty)
    }

    // Fork (upstream PR #2348): a container can stay the most recent child of the workspace after its last window is gone.
    // toLiveFocus must skip it instead of falling back to the first leaf in tree order
    @Test func testToLiveFocus_skipsEmptyMacosFullscreenContainer() {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            assertTrue(TestWindow.new(id: 2, parent: $0).focusWindow())
        }
        let fullscreenWindow = TestWindow.new(id: 3, parent: workspace.macOsNativeFullscreenWindowsContainer)
        assertTrue(fullscreenWindow.focusWindow())

        fullscreenWindow.unbindFromParent()
        assertEquals(workspace.toLiveFocus().windowOrNil?.windowId, 2)
    }

    // Upstream re-introduced a floating windows container, which can be left empty as the most recent child the same way
    @Test func testToLiveFocus_skipsEmptyFloatingWindowsContainer() {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            assertTrue(TestWindow.new(id: 2, parent: $0).focusWindow())
        }
        let floatingWindow = TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer)
        assertTrue(floatingWindow.focusWindow())

        floatingWindow.unbindFromParent()
        assertEquals(workspace.toLiveFocus().windowOrNil?.windowId, 2)
    }

    @Test func testToLiveFocus_skipsEmptyTilingContainer() {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        assertTrue(TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer).focusWindow())
        let tilingWindow = TestWindow.new(id: 3, parent: workspace.rootTilingContainer)
        assertTrue(tilingWindow.focusWindow())

        tilingWindow.unbindFromParent()
        assertEquals(workspace.toLiveFocus().windowOrNil?.windowId, 2)
    }

    @Test func testBindWeightAuto_skipsTombstones() {
        let root = Workspace.get(byName: name).rootTilingContainer
        TestWindow.new(id: 1, parent: root, adaptiveWeight: 2)
        TestWindow.new(id: 2, parent: root, adaptiveWeight: 10).lifeStatus = .invisible
        TestWindow.new(id: 3, parent: root, adaptiveWeight: 4)
        TilingContainer.newVTiles(parent: root, adaptiveWeight: 20).lifeStatus = .deadOrInvisible

        let window = TestWindow.new(id: 4, parent: root, adaptiveWeight: WEIGHT_AUTO)
        assertEquals(window.getWeight(root.orientation), 3) // (2 + 4) / 2
    }

    @Test func testBindWeightAuto_onlyTombstoneSiblings() {
        let root = Workspace.get(byName: name).rootTilingContainer
        TestWindow.new(id: 1, parent: root, adaptiveWeight: 10).lifeStatus = .dead
        TestWindow.new(id: 2, parent: root, adaptiveWeight: 20).lifeStatus = .invisible

        let window = TestWindow.new(id: 3, parent: root, adaptiveWeight: WEIGHT_AUTO)
        assertEquals(window.getWeight(root.orientation), 15) // (10 + 20) / 2
    }

    @Test func testBindWeightAuto_noSiblings() {
        let root = Workspace.get(byName: name).rootTilingContainer

        let window = TestWindow.new(id: 1, parent: root, adaptiveWeight: WEIGHT_AUTO)
        assertEquals(window.getWeight(root.orientation), 1)
    }

    @Test func testNormalizeContainers_dontRemoveRoot() {
        let workspace = Workspace.get(byName: name)
        weak let root = workspace.rootTilingContainer
        func test() {
            #expect(root != nil)
            #expect(root!.isEffectivelyEmpty)
            workspace.normalizeContainers()
            #expect(root != nil)
        }
        test()

        config.enableNormalizationFlattenContainers = true
        test()
    }

    @Test func testNormalizeContainers_singleWindowChild() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 0, parent: $0)
            TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 1, parent: $0)
            }
        }
        workspace.normalizeContainers()
        assertEquals(
            .h_tiles([.window(0), .window(1)]),
            workspace.rootTilingContainer.layoutDescription,
        )
    }

    @Test func testNormalizeContainers_rootSingleContainerChild() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        var window3: TestWindow!
        workspace.rootTilingContainer.apply {
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 1, parent: $0)
                TestWindow.new(id: 2, parent: $0)
            }
            window3 = TestWindow.new(id: 3, parent: $0)
        }
        window3.unbindFromParent()
        workspace.normalizeContainers()
        assertEquals(
            workspace.rootTilingContainer.layoutDescription,
            .v_tiles([.window(1), .window(2)]),
        )
    }

    @Test func testNormalizeContainers_flattenInsideMustBeFlattenedContainer() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        var window4: TestWindow!
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 2, parent: $0).lifeStatus = .invisible
                TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                    TestWindow.new(id: 3, parent: $0)
                    window4 = TestWindow.new(id: 4, parent: $0)
                }
            }
        }
        workspace.normalizeContainers()
        window4.unbindFromParent()
        workspace.normalizeContainers()
        assertEquals(
            workspace.rootTilingContainer.layoutDescription,
            .h_tiles([.window(1), .v_tiles([.window(2), .window(3)])]),
        )
    }

    @Test func testNormalizeContainers_removeEffectivelyEmpty() {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                _ = TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1)
            }
        }
        assertEquals(workspace.rootTilingContainer.children.count, 1)
        workspace.normalizeContainers()
        assertEquals(workspace.rootTilingContainer.children.count, 0)
    }

    @Test func testNormalizeContainers_bsp_forceBinary() {
        config.enableNormalizationBinaryTree = true
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
            TestWindow.new(id: 3, parent: $0)
            TestWindow.new(id: 4, parent: $0)
        }
        workspace.normalizeContainers()
        // 1920x1080 → root .h; split → first child rect is half-width 960x1080 → .v; next .h; etc.
        assertEquals(
            .h_tiles([
                .window(1),
                .v_tiles([
                    .window(2),
                    .h_tiles([.window(3), .window(4)]),
                ]),
            ]),
            workspace.rootTilingContainer.layoutDescription,
        )
    }

    @Test func testNormalizeContainers_bsp_orientsByRect() {
        config.enableNormalizationBinaryTree = true
        let workspace = Workspace.get(byName: name)
        // Start with the "wrong" orientation; BSP should flip it.
        workspace.rootTilingContainer.apply {
            $0.setOrientation(.v)
            TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
        }
        workspace.normalizeContainers()
        // 1920x1080 wide → .h
        assertEquals(
            .h_tiles([.window(1), .window(2)]),
            workspace.rootTilingContainer.layoutDescription,
        )
    }

    @Test func testNormalizeContainers_flattenContainers() {
        let workspace = Workspace.get(byName: name) // Don't cache root node
        workspace.rootTilingContainer.apply {
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 1, parent: $0, adaptiveWeight: 1)
            }
        }
        workspace.normalizeContainers()
        #expect(workspace.rootTilingContainer.children.singleOrNil() is TilingContainer)

        config.enableNormalizationFlattenContainers = true
        workspace.normalizeContainers()
        #expect(workspace.rootTilingContainer.children.singleOrNil() is TestWindow)
    }

    @Test func testMostRecentWindowRecursive_skipsEmptyFloatingContainer() {
        let workspace = Workspace.get(byName: name)
        var window2: Window!
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            window2 = TestWindow.new(id: 2, parent: $0)
            TestWindow.new(id: 3, parent: $0)
        }
        window2.markAsMostRecentChild()
        TestWindow.new(id: 4, parent: workspace.floatingWindowsContainer).unbindFromParent()

        assertEquals(workspace.mostRecentWindowRecursive, window2)
    }

    @Test func testMostRecentWindowRecursive_skipsEmptyRootTilingContainer() {
        let workspace = Workspace.get(byName: name)
        let floating = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer).unbindFromParent()

        assertEquals(workspace.mostRecentWindowRecursive, floating)
    }
}
