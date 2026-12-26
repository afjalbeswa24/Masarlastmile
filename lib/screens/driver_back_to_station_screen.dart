import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'driver_cod_screen.dart';
import 'driver_return_items_tab.dart';

/// Driver app: everything the driver must hand back at the station.
/// Two parts: COD (cash) and Items (returned goods).
class DriverBackToStationScreen extends StatelessWidget {
  const DriverBackToStationScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Back to station'),
          backgroundColor: AppColors.navy,
          foregroundColor: Colors.white,
          bottom: const TabBar(
            indicatorColor: Colors.white,
            labelColor: Colors.white,
            unselectedLabelColor: Color(0xFF9DB6D8),
            tabs: [
              Tab(icon: Icon(Icons.payments_outlined), text: 'COD'),
              Tab(icon: Icon(Icons.inventory_2_outlined), text: 'Items'),
            ],
          ),
        ),
        body: const TabBarView(
          children: [
            DriverCodScreen(embedded: true),
            DriverReturnItemsTab(),
          ],
        ),
      ),
    );
  }
}
